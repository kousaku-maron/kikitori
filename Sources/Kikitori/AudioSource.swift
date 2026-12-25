import Foundation
import MeetingCore

/// Produces the two raw tracks (`mic.caf`, `system.caf`) in a meeting folder and feeds
/// the same frames to the echo-cancel pipeline.
protocol AudioSource: AnyObject {
    var sampleRate: Double { get }
    var micName: String { get }
    var systemName: String { get }
    var micMeter: LevelMeter { get }
    var systemMeter: LevelMeter { get }
    /// What the devices give now, or nil when there are none.
    var status: CaptureStatus? { get }
    func start(pipeline: EchoCancelPipeline) throws
    func stop()
}

extension AudioSource {
    var status: CaptureStatus? { nil }
}

/// Test source (`--replay <meeting folder>`): plays an earlier meeting's raw tracks into a
/// new meeting in real time, without the microphone or speakers.
final class ReplaySource: AudioSource {
    let sampleRate: Double
    let micName: String
    let systemName: String
    let micMeter = LevelMeter()
    let systemMeter = LevelMeter()

    private let mic: [Float]
    private let system: [Float]
    private let queue = DispatchQueue(label: "app.kikitori.replay", qos: .userInitiated)
    private var timer: DispatchSourceTimer?
    private var position = 0

    init(from source: URL, into folder: URL) throws {
        for name in [MeetingStore.micFileName, MeetingStore.systemFileName] {
            try FileManager.default.copyItem(at: source.appendingPathComponent(name), to: folder.appendingPathComponent(name))
        }
        // Who spoke when, and when I was muted, belong to the audio, so a replay keeps them instead of
        // reading the screen.
        for name in [MeetingStore.speakersFileName, MeetingStore.micStateFileName] {
            try? FileManager.default.copyItem(at: source.appendingPathComponent(name), to: folder.appendingPathComponent(name))
        }
        let micTrack = try readMonoTrack(source.appendingPathComponent(MeetingStore.micFileName))
        let systemTrack = try readMonoTrack(source.appendingPathComponent(MeetingStore.systemFileName))
        sampleRate = micTrack.rate
        mic = micTrack.samples
        system = systemTrack.samples
        micName = "replay of \(source.lastPathComponent) (mic)"
        systemName = "replay of \(source.lastPathComponent) (system)"
    }

    func start(pipeline: EchoCancelPipeline) throws {
        let started = ContinuousClock.now
        let total = min(mic.count, system.count)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(20), leeway: .milliseconds(2))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let elapsed = (ContinuousClock.now - started) / .seconds(1)
            let target = min(Int(elapsed * self.sampleRate), total)
            guard target > self.position else { return }
            let range = self.position..<target
            self.mic[range].withUnsafeBufferPointer { m in
                self.system[range].withUnsafeBufferPointer { s in
                    pipeline.push(mic: m.baseAddress!, system: s.baseAddress!, frames: range.count)
                }
            }
            self.micMeter.update(self.mic[range].map(abs).max() ?? 0)
            self.systemMeter.update(self.system[range].map(abs).max() ?? 0)
            self.position = target
        }
        timer.resume()
        self.timer = timer
    }

    func stop() {
        timer?.cancel()
        queue.sync {}
    }
}
