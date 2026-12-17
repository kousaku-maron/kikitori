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
    }

    enum Phase {
        case idle
        case starting
        case recording(Session)
        /// Recording stopped; the final pass is running.
        case finishing(done: Int, total: Int)
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle
    /// The meeting shown under the controls after recording: its folder and final transcript.
    @Published private(set) var result: (folder: URL, transcript: Transcript?)?
    /// Why transcription is off or failed, shown under the controls.
    @Published private(set) var notice: String?

    var isIdle: Bool {
        switch phase {
        case .idle, .failed: true
        default: false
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
    /// Used for unattended test runs: `open build/kikitori.app --args --record-seconds 120`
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

    private func start() async {
        phase = .starting
        result = nil
        let replay = Self.replayFolder
        let micAllowed = replay != nil ? true : await AVCaptureDevice.requestAccess(for: .audio)
        guard micAllowed else {
            phase = .failed("マイクの許可がありません。システム設定 > プライバシーとセキュリティ > マイク で kikitori をオンにしてください。")
            return
        }
        do {
            let startedAt = Date()
            let id = MeetingStore.makeID(startedAt: startedAt)
            let folder = try MeetingStore.createFolder(id: id)
            let source: AudioSource = try replay.map { try ReplaySource(from: $0, into: folder) }
                ?? CaptureEngine(folder: folder)
            let record = MeetingRecord(
                id: id, state: .recording, startedAt: startedAt, endedAt: nil,
                sampleRate: source.sampleRate,
                devices: .init(mic: source.micName, system: source.systemName))
            let live: LiveTranscription?
            switch TranscriptionSettings.makeTranscriber() {
            case .success(let transcriber):
                live = LiveTranscription(transcriber: transcriber, meetingId: id, folder: folder, record: { record })
                notice = nil
            case .failure(let error):
                live = nil
                notice = "\(error) 録音は続けます。"
            }
            let pipeline = try EchoCancelPipeline(
                captureRate: source.sampleRate,
                outputURL: folder.appendingPathComponent(MeetingStore.micEchoCancelledFileName),
                onAudio: live?.onAudio ?? { _ in })
            try MeetingStore.write(record, to: folder)
            pipeline.start()
            try source.start(pipeline: pipeline)
            log.info("recording to \(folder.path, privacy: .public)")
            let activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .idleSystemSleepDisabled], reason: "Recording a meeting")
            phase = .recording(Session(source: source, pipeline: pipeline, folder: folder, record: record,
                                       activity: activity, live: live))
        } catch {
            log.error("start failed: \(String(describing: error), privacy: .public)")
            phase = .failed("録音を開始できませんでした: \(error)")
        }
    }

    private func stop(_ session: Session) async {
        session.source.stop()
        session.pipeline.finish()
        session.live?.cancel()
        ProcessInfo.processInfo.endActivity(session.activity)
        var record = session.record
        record.endedAt = Date()
        let liveTranscript = session.live?.transcript
        result = (session.folder, liveTranscript)

        guard let transcriber = session.live?.transcriber else {
            record.state = .done
            finish(record, folder: session.folder)
            return
        }
        record.state = .transcribing
        try? MeetingStore.write(record, to: session.folder)
        phase = .finishing(done: 0, total: 0)
        let started = ContinuousClock.now
        do {
            let transcript = try await FinalTranscription.run(
                folder: session.folder, meetingId: record.id, transcriber: transcriber,
                progress: { progress in Task { @MainActor in self.phase = .finishing(done: progress.done, total: progress.total) } })
            let seconds = (ContinuousClock.now - started) / .seconds(1)
            log.info("final pass took \(seconds, format: .fixed(precision: 1)) s")
            try MeetingStore.write(transcript, record: record, to: session.folder)
            result = (session.folder, transcript)
        } catch {
            log.error("final pass failed: \(String(describing: error), privacy: .public)")
            notice = "清書に失敗しました: \(error)"
            if let liveTranscript { try? MeetingStore.write(liveTranscript, record: record, to: session.folder) }
        }
        record.state = .done
        finish(record, folder: session.folder)
    }

    private func finish(_ record: MeetingRecord, folder: URL) {
        do {
            try MeetingStore.write(record, to: folder)
            phase = .idle
        } catch {
            phase = .failed("meeting.json を書けませんでした: \(error)")
        }
    }
}
