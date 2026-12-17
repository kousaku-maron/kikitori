import AppKit
import AVFoundation
import Foundation

@MainActor
final class Recorder: ObservableObject {
    struct Session {
        let engine: CaptureEngine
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
        try? await Task.sleep(for: .seconds(seconds))
        stop(session)
        NSApplication.shared.terminate(nil)
    }

    private func start() async {
        phase = .starting
        log.info("mic authorization before request: \(AVCaptureDevice.authorizationStatus(for: .audio).rawValue)")
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            phase = .failed("マイクの許可がありません。システム設定 > プライバシーとセキュリティ > マイク で kikitori をオンにしてください。")
            return
        }
        do {
            let startedAt = Date()
            let id = MeetingStore.makeID(startedAt: startedAt)
            let folder = try MeetingStore.createFolder(id: id)
            let engine = try CaptureEngine(folder: folder)
            let record = MeetingRecord(
                id: id, state: .recording, startedAt: startedAt, endedAt: nil,
                sampleRate: engine.sampleRate,
                devices: .init(mic: engine.micName, system: CaptureEngine.systemSourceName))
            try MeetingStore.write(record, to: folder)
            try engine.start()
            log.info("recording to \(folder.path, privacy: .public)")
            lastFolder = folder
            let activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .idleSystemSleepDisabled], reason: "Recording a meeting")
            phase = .recording(Session(engine: engine, folder: folder, record: record, activity: activity))
        } catch {
            log.error("start failed: \(String(describing: error), privacy: .public)")
            phase = .failed("録音を開始できませんでした: \(error)")
        }
    }

    private func stop(_ session: Session) {
        let summary = session.engine.stop()
        ProcessInfo.processInfo.endActivity(session.activity)
        var record = session.record
        record.endedAt = Date()
        record.state = .done
        let diff = summary.micFrames - summary.systemFrames
        log.info("stopped: mic \(summary.micFrames) frames, system \(summary.systemFrames) frames, diff \(diff)")
        do {
            try MeetingStore.write(record, to: session.folder)
            phase = .idle
        } catch {
            phase = .failed("meeting.json を書けませんでした: \(error)")
        }
    }
}
