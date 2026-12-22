import AppKit
import AVFoundation
import Foundation
import MeetAX

/// Records one meeting at a time, whatever the window shows. When it stops, the library takes the
/// meeting over for its final pass, and the next recording can start.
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
        case failed(Notice)

        var isIdle: Bool {
            switch self {
            case .idle, .failed: true
            default: false
            }
        }
    }

    @Published private(set) var phase: Phase = .idle
    /// Why the meeting being recorded gets no text for now.
    @Published private(set) var notice: Notice?

    private let library: MeetingLibrary
    /// Stands in for the devices of this Mac.
    private let source: ((URL) throws -> AudioSource)?

    /// Stands in for the browsers of this Mac.
    private let page: MeetPageSource?

    init(library: MeetingLibrary, source: ((URL) throws -> AudioSource)? = Recorder.replay, page: MeetPageSource? = nil) {
        self.library = library
        self.source = source
        self.page = page
    }

    var isIdle: Bool { phase.isIdle }

    /// Between 録音開始 and the first sound, when `toggle` does nothing.
    var isStarting: Bool { if case .starting = phase { true } else { false } }

    /// The meeting being recorded.
    var recording: MeetingRecord? { if case .recording(let session) = phase { session.record } else { nil } }

    func toggle() async {
        switch phase {
        case .idle, .failed: await start()
        case .recording: stop()
        case .starting: break
        }
    }

    /// `--record-seconds N`: record for N seconds, wait for the final pass, then quit.
    /// Used for unattended test runs: `open "build.noindex/kikitori Dev.app" --args --record-seconds 120`
    func runScriptedRecordingIfRequested() async {
        let args = CommandLine.arguments
        guard let flag = args.firstIndex(of: "--record-seconds"), flag + 1 < args.count,
              let seconds = Double(args[flag + 1]) else { return }
        await start()
        guard let id = recording?.id else { return }
        // Task.sleep's default tolerance lets a long sleep end ~6% late; sleep to a deadline instead.
        try? await Task.sleep(until: .now + .seconds(seconds), tolerance: .milliseconds(10), clock: .continuous)
        stop()
        await library.finalPassEnded(id)
        NSApplication.shared.terminate(nil)
    }

    /// `--replay <meeting folder>`: use an earlier meeting's tracks instead of the devices.
    nonisolated static var replay: ((URL) throws -> AudioSource)? {
        let args = CommandLine.arguments
        guard let flag = args.firstIndex(of: "--replay"), flag + 1 < args.count else { return nil }
        return { try ReplaySource(from: URL(fileURLWithPath: args[flag + 1]), into: $0) }
    }

    /// `--watch-meet`, with `--replay`: reads the call that is open now, so that muting there takes
    /// words out of the replayed microphone.
    private var watchesMeet: Bool { source == nil || CommandLine.arguments.contains("--watch-meet") }

    private func start() async {
        phase = .starting
        let micAllowed = source != nil ? true : await AVCaptureDevice.requestAccess(for: .audio)
        guard micAllowed else {
            phase = .failed(Notice(tone: .error, title: "マイクの許可がないので、録音を始められません",
                                   text: "システム設定の「プライバシーとセキュリティ」>「マイク」で、\(AppEdition.current.name) をオンにしてください。", action: .openSetup))
            return
        }
        var folder: URL?
        var pipeline: EchoCancelPipeline?
        var live: LiveTranscription?
        do {
            let (id, createdFolder) = try MeetingStore.createFolder(id: MeetingStore.makeID(startedAt: Date()), in: library.root)
            folder = createdFolder
            let folder = createdFolder
            let devices = try source?(folder) ?? CaptureEngine(folder: folder)
            var record = MeetingRecord(
                id: id, state: .recording, startedAt: Date(), endedAt: nil,
                sampleRate: devices.sampleRate,
                devices: .init(mic: devices.micName, system: devices.systemName))
            let mute = MuteWatch(folder: folder)
            switch library.makeTranscriber() {
            case .success(let transcriber):
                let snapshot = record
                live = LiveTranscription(transcriber: transcriber, meetingId: id, folder: folder, mute: mute,
                                         liveFirst: library.liveFirst, record: { snapshot })
                notice = !watchesMeet || MeetPageAccess.isAllowed || MeetPageAccess.isDeclined ? nil : .cannotReadMute
            case .failure(let error):
                notice = .whileRecording(error)
            }
            let echoCancel = try EchoCancelPipeline(
                captureRate: devices.sampleRate,
                outputURL: folder.appendingPathComponent(MeetingStore.micEchoCancelledFileName),
                onAudio: live?.onAudio ?? { _ in })
            pipeline = echoCancel
            echoCancel.start()
            // Segment times count from the first captured frame, so take startedAt here.
            record.startedAt = Date()
            try MeetingStore.write(record, to: folder)
            let started = ContinuousClock.now
            try devices.start(pipeline: echoCancel)
            let meet = (page ?? (watchesMeet ? MeetWatch.browsers() : nil)).map {
                MeetWatch.start(reading: $0, folder: folder, started: started, mute: mute,
                                recordedSeconds: { echoCancel.recordedSeconds },
                                onTitle: { [library] title in Task { @MainActor in library.fillTitle(title, of: id) } })
            }
            if let speakers = meet?.speakers { live?.name(from: speakers) }
            log.info("recording to \(folder.path, privacy: .public)")
            let activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .idleSystemSleepDisabled], reason: "Recording a meeting")
            library.liveFirst.isRecording = true
            library.refresh()
            phase = .recording(Session(source: devices, pipeline: echoCancel, folder: folder, record: record,
                                       activity: activity, live: live, meet: meet))
        } catch {
            log.error("start failed: \(String(describing: error), privacy: .public)")
            pipeline?.finish()
            live?.cancel()
            if let folder { try? FileManager.default.removeItem(at: folder) }  // nothing usable was recorded
            library.refresh()
            phase = .failed(.failed("録音を始められませんでした", error))
        }
    }

    /// Ends the recording, if there is one. Quitting the app ends it the same way.
    func stop() {
        guard case .recording(let session) = phase else { return }
        session.source.stop()
        // Before the pipeline, whose clock it reads.
        if let name = session.meet?.stop() { SpeakerNameSettings.selfName = name }
        session.pipeline.finish()
        session.live?.cancel()
        ProcessInfo.processInfo.endActivity(session.activity)
        var record = session.record
        record.endedAt = Date()
        // The key or the model may have come while recording.
        library.recordingEnded(record, live: session.live?.transcript,
                               transcriber: session.live.map { .success($0.transcriber) } ?? library.makeTranscriber())
        library.liveFirst.isRecording = false
        notice = nil
        phase = .idle
    }
}
