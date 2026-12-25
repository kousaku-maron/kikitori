import CoreAudio
import Foundation
@testable import Kikitori
@testable import MeetingCore

/// Devices that exist only in a test, with a clock of their own. Each microphone and the other side
/// have a constant level, so that a track shows what was recorded when.
final class FakeCaptureDevices: CaptureDevices, @unchecked Sendable {
    struct Mic: Equatable {
        var name: String
        var rate = 48_000.0
        var level: Float
        /// Listed by macOS, whether it gives any sound or not.
        var gives = true
    }

    private let lock = NSRecursiveLock()
    private var state = (time: 500.0, mic: Mic?.none, system: Float?.none, outputRate: 48_000.0)
    private var rigs: [Rig] = []
    /// Until it is signaled, no rig closes.
    var stuck: DispatchSemaphore?

    init(mic: Mic?, system: Float? = 0.2) { (state.mic, state.system) = (mic, system) }

    var time: Double { lock.withLock { state.time } }
    /// The default input device. One that is taken away gives no more sound.
    var mic: Mic? { get { lock.withLock { state.mic } } set { lock.withLock { state.mic = newValue } } }
    /// The level of the other apps, or nil when a tap cannot be made.
    var system: Float? { get { lock.withLock { state.system } } set { lock.withLock { state.system = newValue } } }
    var outputRate: Double { get { lock.withLock { state.outputRate } } set { lock.withLock { state.outputRate = newValue } } }
    var openRigs: Int { lock.withLock { rigs.count } }
    /// Microphones that are plugged in but not the default any more.
    var others: [Mic] = []

    var setup: CaptureSetup {
        CaptureSetup(mic: mic?.name, micRate: mic?.rate ?? 0, micChannels: [1], output: "speaker", outputRate: outputRate)
    }

    func open(_ sides: CaptureSides) throws -> CaptureRig {
        if sides != .system, mic == nil { throw CoreAudioError(status: kAudioHardwareBadDeviceError, operation: "find default input device") }
        if sides != .mic, system == nil { throw CoreAudioError(status: kAudioHardwareUnspecifiedError, operation: "tap") }
        return Rig(self, sides, sides == .system ? nil : mic)
    }

    /// Lets the devices play, and the engine do what is due.
    func run(_ engine: CaptureEngine, _ seconds: Double) {
        for step in 1...Int((seconds * 100).rounded()) {
            let playing = lock.withLock {
                state.time += 0.01
                return rigs
            }
            playing.forEach { $0.play() }
            if step % 10 == 0 { engine.step() }
        }
    }

    private final class Rig: CaptureRig {
        let sides: CaptureSides
        let sampleRate: Double
        let micName: String?
        private let devices: FakeCaptureDevices
        private let mic: Mic?
        private var take: ((CaptureBlock) -> Void)?
        private var queue: DispatchQueue?

        init(_ devices: FakeCaptureDevices, _ sides: CaptureSides, _ mic: Mic?) {
            (self.devices, self.sides, self.mic) = (devices, sides, mic)
            sampleRate = mic?.rate ?? 48_000
            micName = mic?.name
        }

        func start(on queue: DispatchQueue, take: @escaping (CaptureBlock) -> Void) throws {
            (self.queue, self.take) = (queue, take)
            devices.lock.withLock { devices.rigs.append(self) }
        }

        func stop() {
            devices.stuck?.wait()
            devices.lock.withLock { devices.rigs.removeAll { $0 === self } }
            queue?.sync {}
        }

        func play() {
            if let mic {
                guard let now = ([devices.mic].compactMap { $0 } + devices.others).first(where: { $0.name == mic.name }), now.gives else { return }
            }
            let frames = Int(sampleRate / 100)
            var (mine, theirs) = ([Float](repeating: mic?.level ?? 0, count: frames), [Float](repeating: devices.system ?? 0, count: frames))
            queue?.sync {
                mine.withUnsafeMutableBufferPointer { mine in
                    theirs.withUnsafeMutableBufferPointer { theirs in
                        take?(CaptureBlock(mic: sides == .system ? nil : mine.baseAddress, system: sides == .mic ? nil : theirs.baseAddress,
                                           frames: frames, start: devices.time - 0.01))
                    }
                }
            }
        }
    }
}
