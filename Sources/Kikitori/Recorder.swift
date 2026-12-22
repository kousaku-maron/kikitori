import AppKit
import AVFoundation
import Foundation

@MainActor
final class Recorder: ObservableObject {
    struct Session {
        let source: AudioSource
        let pipeline: EchoCancelPipeline
        let folder: URL
        var record: MeetingRecord
        /// Keeps App Nap and idle sleep away while recording.
        let activity: NSObjectProtocol
        let live: LiveTranscription?
        let meet: MeetWatch?
    }

    enum Phase {
        case idle
        case starting
        case recording(Session)
        /// Recording stopped; the final pass is running.
        case finishing(done: Int, total: Int)
        case failed(Notice)

        var isIdle: Bool {
            switch self {
            case .idle, .failed: true
            default: false
            }
        }
    }

    @Published private(set) var phase: Phase = .idle
    /// The meeting shown under the controls after recording: its folder and final transcript.
    @Published private(set) var result: (folder: URL, transcript: Transcript?)?
    /// Why transcription is off or failed.
    @Published private(set) var notice: Notice?
    /// The title the user gave the meeting being recorded or finished, if any.
    @Published private(set) var title: String?

    /// Fired when a meeting settles or a settled meeting is renamed.
    var onMeetingChanged: ((String) -> Void)?

    var isIdle: Bool { phase.isIdle }

    /// False while starting up or finishing, when `toggle` does nothing.
    var canToggle: Bool {
        switch phase {
        case .idle, .failed, .recording: true
        case .starting, .finishing: false
        }
    }

    func toggle() async {
        switch phase {
        case .idle, .failed: await start()
        case .recording(let session): await stop(session)
        case .starting, .finishing: break
        }
    }

    /// `--record-seconds N`: record for N seconds, wait for the final pass, then quit.
    /// Used for unattended test runs: `open "build.noindex/kikitori Dev.app" --args --record-seconds 120`
    func runScriptedRecordingIfRequested() async {
        let args = CommandLine.arguments
        guard let flag = args.firstIndex(of: "--record-seconds"), flag + 1 < args.count,
              let seconds = Double(args[flag + 1]) else { return }
        await start()
        guard case .recording(let session) = phase else { return }
        // Task.sleep's default tolerance lets a long sleep end ~6% late; sleep to a deadline instead.
        try? await Task.sleep(until: .now + .seconds(seconds), tolerance: .milliseconds(10), clock: .continuous)
        await stop(session)
        NSApplication.shared.terminate(nil)
    }

    /// `--replay <meeting folder>`: use an earlier meeting's tracks instead of the devices.
    private static var replayFolder: URL? {
        let args = CommandLine.arguments
        guard let flag = args.firstIndex(of: "--replay"), flag + 1 < args.count else { return nil }
        return URL(fileURLWithPath: args[flag + 1])
    }

    /// `--watch-meet`, with `--replay`: reads the call that is open now, so that muting there takes
    /// words out of the replayed microphone.
    private static var watchesMeet: Bool { replayFolder == nil || CommandLine.arguments.contains("--watch-meet") }

    private func start() async {
        phase = .starting
        result = nil
        title = nil
        let replay = Self.replayFolder
        let micAllowed = replay != nil ? true : await AVCaptureDevice.requestAccess(for: .audio)
        guard micAllowed else {
            phase = .failed(Notice(tone: .error, title: "マイクの許可がないので、録音を始められません",
                                   text: "システム設定の「プライバシーとセキュリティ」>「マイク」で、\(AppEdition.current.name) をオンにしてください。", action: .openSetup))
            return
        }
        var folder: URL?
        var pipeline: EchoCancelPipeline?
        var live: LiveTranscription?
        do {
            let (id, createdFolder) = try MeetingStore.createFolder(id: MeetingStore.makeID(startedAt: Date()))
            folder = createdFolder
            let folder = createdFolder
            let source: AudioSource = try replay.map { try ReplaySource(from: $0, into: folder) }
                ?? CaptureEngine(folder: folder)
            var record = MeetingRecord(
                id: id, state: .recording, startedAt: Date(), endedAt: nil,
                sampleRate: source.sampleRate,
                devices: .init(mic: source.micName, system: source.systemName))
            let mute = MuteWatch(folder: folder)
            switch TranscriptionSettings.makeTranscriber() {
            case .success(let transcriber):
                let snapshot = record
                live = LiveTranscription(transcriber: transcriber, meetingId: id, folder: folder, mute: mute, record: { snapshot })
                notice = !Self.watchesMeet || MeetPageAccess.isAllowed || MeetPageAccess.isDeclined ? nil : .cannotReadMute
            case .failure(let error):
                notice = .whileRecording(error)
            }
            let echoCancel = try EchoCancelPipeline(
                captureRate: source.sampleRate,
                outputURL: folder.appendingPathComponent(MeetingStore.micEchoCancelledFileName),
                onAudio: live?.onAudio ?? { _ in })
            pipeline = echoCancel
            echoCancel.start()
            // Segment times count from the first captured frame, so take startedAt here.
            record.startedAt = Date()
            try MeetingStore.write(record, to: folder)
            let started = ContinuousClock.now
            try source.start(pipeline: echoCancel)
            let meet = Self.watchesMeet ? MeetWatch.startIfAllowed(folder: folder, started: started, mute: mute,
                                                                   recordedSeconds: { echoCancel.recordedSeconds }) : nil
            log.info("recording to \(folder.path, privacy: .public)")
            let activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .idleSystemSleepDisabled], reason: "Recording a meeting")
            phase = .recording(Session(source: source, pipeline: echoCancel, folder: folder, record: record,
                                       activity: activity, live: live, meet: meet))
        } catch {
            log.error("start failed: \(String(describing: error), privacy: .public)")
            pipeline?.finish()
            live?.cancel()
            if let folder { try? FileManager.default.removeItem(at: folder) }  // nothing usable was recorded
            phase = .failed(.failed("録音を始められませんでした", error))
        }
    }

    private func stop(_ session: Session) async {
        // Stop once: a scripted run's timer and the 停止 button can both get here.
        guard case .recording(let current) = phase, current.folder == session.folder else { return }
        phase = .finishing(done: 0, total: 0)
        stopRecording(session)
        if notice == .cannotReadMute { notice = nil }
        ProcessInfo.processInfo.endActivity(session.activity)
        var record = session.record
        record.endedAt = Date()
        let liveTranscript = session.live?.transcript
        result = (session.folder, liveTranscript)

        guard let transcriber = session.live?.transcriber else {
            record.state = .done
            notice = notice.map { Notice(title: "音声だけを保存しました", text: "文字起こしの用意ができたら、会議を開いて「清書する」を押してください。", action: $0.action) }
            finish(record, folder: session.folder)
            return
        }
        record.state = .transcribing
        try? MeetingStore.write(record, to: session.folder)
        finishing = (session.folder, record)
        let started = ContinuousClock.now
        do {
            let transcript = try await FinalTranscription.run(
                folder: session.folder, meetingId: record.id, transcriber: transcriber,
                progress: { progress in self.phase = .finishing(done: progress.done, total: progress.total) })
            let seconds = (ContinuousClock.now - started) / .seconds(1)
            log.info("final pass took \(seconds, format: .fixed(precision: 1)) s")
            try MeetingStore.write(transcript, record: record, to: session.folder)
            result = (session.folder, transcript)
            if !transcript.missing.isEmpty {
                notice = Notice(title: "清書できなかった区間が \(transcript.missing.count) か所あります", text: "会議を右クリックして「清書し直す」と、もう一度試せます。")
            }
        } catch {
            log.error("final pass failed: \(String(describing: error), privacy: .public)")
            notice = .failed("清書できませんでした。録音は残っています", error)
            if let liveTranscript { try? MeetingStore.write(liveTranscript, record: record, to: session.folder) }
        }
        record.state = .done
        finishing = nil
        finish(record, folder: session.folder)
    }

    /// Renames the meeting being recorded or finished. A blank title goes back to the default.
    func rename(_ title: String?) {
        let folder: URL? = if case .recording(let session) = phase { session.folder } else { result?.folder }
        guard let folder else { return }
        do {
            try MeetingStore.setTitle(title, in: folder)
            self.title = try MeetingStore.readRecord(in: folder).title
            if case .recording = phase {} else {
                onMeetingChanged?(folder.lastPathComponent)
            }
        } catch {
            log.error("rename failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// The meeting whose final pass is running, so quitting can mark it interrupted.
    private var finishing: (folder: URL, record: MeetingRecord)?

    /// Called when the app is asked to quit. Recording: stop cleanly, keep the live transcript,
    /// skip the final pass. Final pass running: mark the meeting interrupted.
    func prepareToQuit() {
        switch phase {
        case .recording(let session):
            stopRecording(session)
            var record = session.record
            record.endedAt = Date()
            record.state = .done
            if let live = session.live?.transcript { try? MeetingStore.write(live, record: record, to: session.folder) }
            try? MeetingStore.write(record, to: session.folder)
            onMeetingChanged?(record.id)
        case .finishing:
            if var record = finishing?.record, let folder = finishing?.folder {
                record.state = .interrupted
                try? MeetingStore.write(record, to: folder)
                onMeetingChanged?(record.id)
            }
        default:
            break
        }
    }

    private func stopRecording(_ session: Session) {
        session.source.stop()
        // It reads the pipeline's clock.
        if let name = session.meet?.stop() { SpeakerNameSettings.selfName = name }
        session.pipeline.finish()
        session.live?.cancel()
    }

    private func finish(_ record: MeetingRecord, folder: URL) {
        do {
            try MeetingStore.write(record, to: folder)
            onMeetingChanged?(record.id)
            phase = .idle
        } catch {
            phase = .failed(.failed("会議の情報を保存できませんでした", error))
        }
    }
}
