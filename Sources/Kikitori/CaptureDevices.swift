import CoreAudio
import Foundation
import MeetingCore

/// Sound of both sides from the same moment, mono, at the rate of its rig. nil for a side that the
/// rig does not record.
struct CaptureBlock {
    let mic: UnsafeMutablePointer<Float>?
    let system: UnsafeMutablePointer<Float>?
    let frames: Int
    /// When the first frame was recorded, in seconds of `hostSeconds`.
    let start: Double
}

/// Which sides a rig records.
enum CaptureSides { case both, mic, system }

/// One opened set of devices. It never follows a change: the next rig does.
protocol CaptureRig: AnyObject {
    var sides: CaptureSides { get }
    var sampleRate: Double { get }
    /// nil when it does not record the microphone.
    var micName: String? { get }
    /// `take` runs on `queue`, and the block is only valid inside it.
    func start(on queue: DispatchQueue, take: @escaping (CaptureBlock) -> Void) throws
    /// Not to be called on that queue.
    func stop()
}

/// The devices that macOS uses now, and in what form. A rig made for other ones is out of date.
struct CaptureSetup: Equatable {
    var mic: String?
    var micRate = 0.0
    var micChannels: [Int] = []
    var output: String?
    var outputRate = 0.0
}

/// Where rigs come from: this Mac, or a test.
protocol CaptureDevices {
    var setup: CaptureSetup { get }
    func open(_ sides: CaptureSides) throws -> CaptureRig
}

/// Seconds of the clock that Core Audio stamps sound with. It stops while the Mac sleeps.
func hostSeconds(_ time: UInt64 = mach_absolute_time()) -> Double { Double(AudioConvertHostTimeToNanos(time)) / 1e9 }

/// The default input device and a process tap of every other process.
struct SystemCaptureDevices: CaptureDevices {
    var setup: CaptureSetup {
        var setup = CaptureSetup()
        if let mic = try? AudioObjectID.defaultInputDevice() {
            setup.mic = try? mic.readString(kAudioDevicePropertyDeviceUID)
            setup.micRate = (try? mic.read(kAudioDevicePropertyNominalSampleRate, initial: Float64(0))) ?? 0
            setup.micChannels = (try? mic.inputBufferChannelCounts()) ?? []
        }
        if let output = try? AudioObjectID.system.read(kAudioHardwarePropertyDefaultOutputDevice, initial: AudioObjectID(kAudioObjectUnknown)) {
            setup.output = try? output.readString(kAudioDevicePropertyDeviceUID)
            setup.outputRate = (try? output.read(kAudioDevicePropertyNominalSampleRate, initial: Float64(0))) ?? 0
        }
        return setup
    }

    func open(_ sides: CaptureSides) throws -> CaptureRig { try AggregateRig(sides) }
}

/// Records the default input device (mic) and a process tap of every other process (system audio)
/// through one private aggregate device, so both tracks share one clock and one IOProc. The mic is
/// the clock source, and the tap is drift-compensated to it. Alone, each keeps its own time.
private final class AggregateRig: CaptureRig {
    let sides: CaptureSides
    let sampleRate: Double
    let micName: String?

    private let aggregateID: AudioObjectID
    private let micBufferCount: Int
    private var ioProcID: AudioDeviceIOProcID?
    private var queue: DispatchQueue?
    private var teardown: [() -> Void]

    private static let maxFrames = 16_384

    init(_ sides: CaptureSides) throws {
        self.sides = sides
        var teardown: [() -> Void] = []
        do {
            var description: [String: Any] = [
                kAudioAggregateDeviceNameKey: "\(AppEdition.current.name) capture",
                kAudioAggregateDeviceUIDKey: "\(AppEdition.current.identifier).aggregate.\(UUID().uuidString)",
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: false,
            ]
            var micChannels: [Int] = []
            if sides == .system {
                micName = nil
            } else {
                let micID = try AudioObjectID.defaultInputDevice()
                let micUID = try micID.readString(kAudioDevicePropertyDeviceUID)
                micName = try micID.readString(kAudioObjectPropertyName)
                micChannels = try micID.inputBufferChannelCounts()
                description[kAudioAggregateDeviceMainSubDeviceKey] = micUID
                description[kAudioAggregateDeviceClockDeviceKey] = micUID
                description[kAudioAggregateDeviceSubDeviceListKey] = [[kAudioSubDeviceUIDKey: micUID]]
            }
            if sides != .mic {
                let excluded = try AudioObjectID.currentProcessObject().map { [$0] } ?? []
                let tap = CATapDescription(monoGlobalTapButExcludeProcesses: excluded)
                tap.name = "\(AppEdition.current.name) system audio"
                tap.uuid = UUID()
                tap.isPrivate = true
                tap.muteBehavior = .unmuted
                var tapID = AudioObjectID(kAudioObjectUnknown)
                try check(AudioHardwareCreateProcessTap(tap, &tapID), "AudioHardwareCreateProcessTap")
                teardown.append { AudioHardwareDestroyProcessTap(tapID) }
                description[kAudioAggregateDeviceTapAutoStartKey] = false
                description[kAudioAggregateDeviceTapListKey] = [[
                    kAudioSubTapUIDKey: tap.uuid.uuidString,
                    kAudioSubTapDriftCompensationKey: true,
                ]]
            }
            var aggregateID = AudioObjectID(kAudioObjectUnknown)
            try check(AudioHardwareCreateAggregateDevice(description as CFDictionary, &aggregateID),
                      "AudioHardwareCreateAggregateDevice")
            teardown.append { AudioHardwareDestroyAggregateDevice(aggregateID) }

            sampleRate = try aggregateID.read(kAudioDevicePropertyNominalSampleRate, initial: Float64(0))
            let layout = try aggregateID.inputBufferChannelCounts()
            log.info("capture of \(String(describing: sides), privacy: .public): mic '\(self.micName ?? "none", privacy: .public)' buffers \(micChannels, privacy: .public); aggregate buffers \(layout, privacy: .public); rate \(self.sampleRate, privacy: .public)")
            // The aggregate lists sub-device streams first, then tap streams.
            guard sampleRate > 0, layout.count == micChannels.count + (sides == .mic ? 0 : 1), Array(layout.prefix(micChannels.count)) == micChannels else {
                throw CoreAudioError(status: kAudioHardwareBadStreamError,
                                     operation: "unexpected aggregate layout \(layout) for mic \(micChannels)")
            }
            (self.aggregateID, micBufferCount) = (aggregateID, micChannels.count)
            self.teardown = teardown
        } catch {
            teardown.reversed().forEach { $0() }
            throw error
        }
    }

    /// Starting the aggregate starts the tap; this is when macOS shows the system-audio prompt.
    func start(on queue: DispatchQueue, take: @escaping (CaptureBlock) -> Void) throws {
        self.queue = queue
        let micScratch = UnsafeMutablePointer<Float>.allocate(capacity: Self.maxFrames)
        let systemScratch = UnsafeMutablePointer<Float>.allocate(capacity: Self.maxFrames)
        teardown.append { micScratch.deallocate(); systemScratch.deallocate() }
        let (sides, rate, micBuffers) = (sides, sampleRate, 0..<micBufferCount)
        let bufferCount = micBufferCount + (sides == .mic ? 0 : 1)

        var procID: AudioDeviceIOProcID?
        try check(AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, queue) { _, input, time, _, _ in
            let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            guard buffers.count == bufferCount, bufferCount > 0 else { return }
            let frames = Int(buffers[0].mDataByteSize) / (4 * max(Int(buffers[0].mNumberChannels), 1))
            guard frames > 0, frames <= Self.maxFrames else { return }
            if sides != .system { mixDown(buffers, range: micBuffers, frames: frames, into: micScratch) }
            if sides != .mic { mixDown(buffers, range: micBuffers.upperBound..<bufferCount, frames: frames, into: systemScratch) }
            let stamp = time.pointee
            let start = stamp.mFlags.contains(.hostTimeValid) ? hostSeconds(stamp.mHostTime) : hostSeconds() - Double(frames) / rate
            take(CaptureBlock(mic: sides == .system ? nil : micScratch, system: sides == .mic ? nil : systemScratch, frames: frames, start: start))
        }, "AudioDeviceCreateIOProcIDWithBlock")
        guard let procID else {
            throw CoreAudioError(status: kAudioHardwareUnspecifiedError, operation: "create IOProc")
        }
        ioProcID = procID
        teardown.append { [aggregateID] in AudioDeviceDestroyIOProcID(aggregateID, procID) }
        try check(AudioDeviceStart(aggregateID, procID), "AudioDeviceStart")
    }

    func stop() {
        if let ioProcID { AudioDeviceStop(aggregateID, ioProcID) }
        queue?.sync {}
        teardown.reversed().forEach { $0() }
        teardown = []
    }
}

/// Averages every channel of `range` buffers (interleaved Float32) into mono `out`.
private func mixDown(_ buffers: UnsafeMutableAudioBufferListPointer, range: Range<Int>, frames: Int, into out: UnsafeMutablePointer<Float>) {
    out.update(repeating: 0, count: frames)
    var totalChannels = 0
    for index in range {
        let buffer = buffers[index]
        let channels = Int(buffer.mNumberChannels)
        guard let data = buffer.mData?.assumingMemoryBound(to: Float.self), channels > 0 else { continue }
        for frame in 0..<frames {
            for channel in 0..<channels { out[frame] += data[frame * channels + channel] }
        }
        totalChannels += channels
    }
    guard totalChannels > 1 else { return }
    let scale = 1 / Float(totalChannels)
    for frame in 0..<frames { out[frame] *= scale }
}

/// What macOS says about the sound of this Mac, for telling a failure from silence.
enum SoundSurroundings {
    /// Whether the microphone in use is muted in macOS or turned down to nothing.
    static var isMicMuted: Bool {
        guard let mic = try? AudioObjectID.defaultInputDevice() else { return false }
        if let muted = try? mic.read(kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeInput, initial: UInt32(0)), muted != 0 { return true }
        return (try? mic.read(kAudioDevicePropertyVolumeScalar, scope: kAudioObjectPropertyScopeInput, initial: Float32(1))) == 0
    }

    static var isAnotherAppPlaying: Bool {
        let own = try? AudioObjectID.currentProcessObject()
        return ((try? AudioObjectID.system.readObjects(kAudioHardwarePropertyProcessObjectList)) ?? []).contains {
            $0 != own && (try? $0.read(kAudioProcessPropertyIsRunningOutput, initial: UInt32(0))) == 1
        }
    }
}
