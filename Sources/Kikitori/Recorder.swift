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
    }

    enum Phase {
        case idle
        case starting
        case recording(Session)
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var lastFolder: URL?

    func toggle() async {
        switch phase {
        case .idle, .failed: await start()
        case .recording(let session): stop(session)
        case .starting: break
        }
    }

    /// `--record-seconds N`: record for N seconds, then quit. Used for unattended test runs:
    /// `open build/kikitori.app --args --record-seconds 120`
    func runScriptedRecordingIfRequested() async {
        let args = CommandLine.arguments
        guard let flag = args.firstIndex(of: "--record-seconds"), flag + 1 < args.count,
              let seconds = Double(args[flag + 1]) else { return }
        await start()
        guard case .recording(let session) = phase else { return }
        // Task.sleep's default tolerance lets a long sleep end ~6% late; sleep to a deadline instead.
        try? await Task.sleep(until: .now + .seconds(seconds), tolerance: .milliseconds(10), clock: .continuous)
        stop(session)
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
            let pipeline = try EchoCancelPipeline(
                captureRate: source.sampleRate,
                outputURL: folder.appendingPathComponent(MeetingStore.micEchoCancelledFileName),
                onAudio: { _ in })
            let record = MeetingRecord(
                id: id, state: .recording, startedAt: startedAt, endedAt: nil,
                sampleRate: source.sampleRate,
                devices: .init(mic: source.micName, system: source.systemName))
            try MeetingStore.write(record, to: folder)
            pipeline.start()
            try source.start(pipeline: pipeline)
            log.info("recording to \(folder.path, privacy: .public)")
            lastFolder = folder
            let activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .idleSystemSleepDisabled], reason: "Recording a meeting")
            phase = .recording(Session(source: source, pipeline: pipeline, folder: folder, record: record, activity: activity))
        } catch {
            log.error("start failed: \(String(describing: error), privacy: .public)")
            phase = .failed("録音を開始できませんでした: \(error)")
        }
    }

    private func stop(_ session: Session) {
        session.source.stop()
        session.pipeline.finish()
        ProcessInfo.processInfo.endActivity(session.activity)
        var record = session.record
        record.endedAt = Date()
        record.state = .done
        do {
            try MeetingStore.write(record, to: session.folder)
            phase = .idle
        } catch {
            phase = .failed("meeting.json を書けませんでした: \(error)")
        }
    }
}
