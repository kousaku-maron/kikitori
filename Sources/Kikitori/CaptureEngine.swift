import AudioToolbox
import CoreAudio
import Foundation
import MeetingCore
import os

let log = Logger(subsystem: AppEdition.current.identifier, category: "capture")

/// Peak level written by the IO thread and read by the UI. The IO side never blocks.
final class LevelMeter: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: Float(0))

    var peak: Float { lock.withLock { $0 } }

    func update(_ value: Float) { _ = lock.withLockIfAvailable { $0 = value } }
}

/// One mono CAF file. `ExtAudioFileWriteAsync` is safe to call from the IO thread.
private final class TrackWriter {
    private let file: ExtAudioFileRef
    private(set) var framesWritten: Int64 = 0

    init(url: URL, sampleRate: Double) throws {
        var fileFormat = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1,
            mBitsPerChannel: 16, mReserved: 0)
        var clientFormat = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 1,
            mBitsPerChannel: 32, mReserved: 0)
        var ref: ExtAudioFileRef?
        try check(
            ExtAudioFileCreateWithURL(url as CFURL, kAudioFileCAFType, &fileFormat, nil, AudioFileFlags.eraseFile.rawValue, &ref),
            "create \(url.lastPathComponent)")
        file = ref!
        try check(
            ExtAudioFileSetProperty(file, kExtAudioFileProperty_ClientDataFormat,
                                    UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &clientFormat),
            "set client format")
        // Priming call: allocates the async buffers off the IO thread.
        try check(ExtAudioFileWriteAsync(file, 0, nil), "prime async writer")
    }

    func write(_ samples: UnsafeMutablePointer<Float>, frames: Int) {
        var list = AudioBufferList(
            mNumberBuffers: 1,
            mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(frames * 4), mData: samples))
        if ExtAudioFileWriteAsync(file, UInt32(frames), &list) == noErr {
            framesWritten += Int64(frames)
        }
    }

    func close() { ExtAudioFileDispose(file) }
}

/// Where capture-rate mono frames go besides the CAF files. Set before `start()`.
final class FrameSink: @unchecked Sendable {
    var pipeline: EchoCancelPipeline?
}

/// Captures the default input device (mic) and a process tap of every other process
/// (system audio) through one private aggregate device, so both tracks share one clock
/// and one IOProc. The mic is the clock source; the tap is drift-compensated to it.
final class CaptureEngine: AudioSource {
    let sampleRate: Double
    let micName: String
    let systemName = "All other apps (Core Audio process tap)"
    let micMeter = LevelMeter()
    let systemMeter = LevelMeter()

    private let ioQueue = DispatchQueue(label: "app.kikitori.io", qos: .userInteractive)
    private let micWriter: TrackWriter
    private let systemWriter: TrackWriter
    private var teardown: [() -> Void] = []
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private let sink = FrameSink()

    private static let maxFrames = 16_384

    init(folder: URL) throws {
        var teardown: [() -> Void] = []
        do {
            let micID = try AudioObjectID.defaultInputDevice()
            let micUID = try micID.readString(kAudioDevicePropertyDeviceUID)
            micName = try micID.readString(kAudioObjectPropertyName)
            let micChannels = try micID.inputBufferChannelCounts()

            let excluded = try AudioObjectID.currentProcessObject().map { [$0] } ?? []
            let tap = CATapDescription(monoGlobalTapButExcludeProcesses: excluded)
            tap.name = "\(AppEdition.current.name) system audio"
            tap.uuid = UUID()
            tap.isPrivate = true
            tap.muteBehavior = .unmuted
            var tapID = AudioObjectID(kAudioObjectUnknown)
            try check(AudioHardwareCreateProcessTap(tap, &tapID), "AudioHardwareCreateProcessTap")
            teardown.append { AudioHardwareDestroyProcessTap(tapID) }

            let description: [String: Any] = [
                kAudioAggregateDeviceNameKey: "\(AppEdition.current.name) capture",
                kAudioAggregateDeviceUIDKey: "\(AppEdition.current.identifier).aggregate.\(UUID().uuidString)",
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: false,
                kAudioAggregateDeviceMainSubDeviceKey: micUID,
                kAudioAggregateDeviceClockDeviceKey: micUID,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: micUID]],
                kAudioAggregateDeviceTapListKey: [[
                    kAudioSubTapUIDKey: tap.uuid.uuidString,
                    kAudioSubTapDriftCompensationKey: true,
                ]],
            ]
            var aggregateID = AudioObjectID(kAudioObjectUnknown)
            try check(AudioHardwareCreateAggregateDevice(description as CFDictionary, &aggregateID),
                      "AudioHardwareCreateAggregateDevice")
            teardown.append { AudioHardwareDestroyAggregateDevice(aggregateID) }

            sampleRate = try aggregateID.read(kAudioDevicePropertyNominalSampleRate, initial: Float64(0))
            let layout = try aggregateID.inputBufferChannelCounts()
            log.info("mic '\(self.micName, privacy: .public)' buffers \(micChannels, privacy: .public); aggregate buffers \(layout, privacy: .public); rate \(self.sampleRate, privacy: .public)")
            // The aggregate lists sub-device streams first, then tap streams.
            guard layout.count == micChannels.count + 1, Array(layout.prefix(micChannels.count)) == micChannels else {
                throw CoreAudioError(status: kAudioHardwareBadStreamError,
                                     operation: "unexpected aggregate layout \(layout) for mic \(micChannels)")
            }

            micWriter = try TrackWriter(url: folder.appendingPathComponent(MeetingStore.micFileName), sampleRate: sampleRate)
            teardown.append { [micWriter] in micWriter.close() }
            systemWriter = try TrackWriter(url: folder.appendingPathComponent(MeetingStore.systemFileName), sampleRate: sampleRate)
            teardown.append { [systemWriter] in systemWriter.close() }

            self.aggregateID = aggregateID
            self.teardown = teardown
            try installIOProc(micBufferCount: micChannels.count)
        } catch {
            teardown.reversed().forEach { $0() }
            throw error
        }
    }

    private func installIOProc(micBufferCount: Int) throws {
        let micScratch = UnsafeMutablePointer<Float>.allocate(capacity: Self.maxFrames)
        let systemScratch = UnsafeMutablePointer<Float>.allocate(capacity: Self.maxFrames)
        teardown.append { micScratch.deallocate(); systemScratch.deallocate() }
        let (micWriter, systemWriter, micMeter, systemMeter, sink) = (micWriter, systemWriter, micMeter, systemMeter, sink)

        var procID: AudioDeviceIOProcID?
        try check(AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, ioQueue) { _, input, _, _, _ in
            let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            guard buffers.count == micBufferCount + 1 else { return }
            let frames = Int(buffers[0].mDataByteSize) / (4 * max(Int(buffers[0].mNumberChannels), 1))
            guard frames > 0, frames <= Self.maxFrames else { return }

            micMeter.update(mixDown(buffers, range: 0..<micBufferCount, frames: frames, into: micScratch))
            micWriter.write(micScratch, frames: frames)
            systemMeter.update(mixDown(buffers, range: micBufferCount..<micBufferCount + 1, frames: frames, into: systemScratch))
            systemWriter.write(systemScratch, frames: frames)
            sink.pipeline?.push(mic: micScratch, system: systemScratch, frames: frames)
        }, "AudioDeviceCreateIOProcIDWithBlock")
        guard let procID else {
            throw CoreAudioError(status: kAudioHardwareUnspecifiedError, operation: "create IOProc")
        }
        ioProcID = procID
        let aggregateID = aggregateID
        teardown.append { AudioDeviceDestroyIOProcID(aggregateID, procID) }
    }

    /// Starting the aggregate starts the tap; this is when macOS shows the system-audio prompt.
    func start(pipeline: EchoCancelPipeline) throws {
        sink.pipeline = pipeline
        do {
            try check(AudioDeviceStart(aggregateID, ioProcID), "AudioDeviceStart")
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        AudioDeviceStop(aggregateID, ioProcID)
        ioQueue.sync {}
        log.info("capture stopped: mic \(self.micWriter.framesWritten) frames, system \(self.systemWriter.framesWritten) frames")
        teardown.reversed().forEach { $0() }
        teardown = []
    }
}

/// Averages every channel of `range` buffers (interleaved Float32) into mono `out`; returns the peak.
private func mixDown(_ buffers: UnsafeMutableAudioBufferListPointer, range: Range<Int>, frames: Int,
                     into out: UnsafeMutablePointer<Float>) -> Float {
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
    var peak: Float = 0
    let scale = totalChannels > 0 ? 1 / Float(totalChannels) : 0
    for frame in 0..<frames {
        out[frame] *= scale
        peak = max(peak, abs(out[frame]))
    }
    return peak
}
