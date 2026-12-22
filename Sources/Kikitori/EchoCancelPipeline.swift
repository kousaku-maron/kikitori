import AudioToolbox
import AVFoundation
import CEchoCancel
import Foundation

/// 16 kHz mono audio ready for transcription. `startFrame` counts 16 kHz frames from the
/// start of the recording, so `startFrame / 16_000` is seconds into the meeting.
struct ProcessedAudio: Sendable {
    let me: [Float]
    let other: [Float]
    let startFrame: Int64
}

/// Takes capture-rate mic and system frames from the IO thread, converts both to 16 kHz,
/// removes the echo of the system track from the mic with WebRTC AEC3, writes the result
/// to `mic.aec.caf`, and hands each processed block to `onAudio` on its own queue.
/// The raw `mic.caf` stays untouched, so this can be redone later.
final class EchoCancelPipeline: @unchecked Sendable {
    static let rate: Double = 16_000

    private let queue = DispatchQueue(label: "app.kikitori.echo-cancel", qos: .userInitiated)
    private let micRing: OpaquePointer
    private let systemRing: OpaquePointer
    private let canceller: OpaquePointer
    private let captureRate: Double
    private let frameSize: Int
    private let micConverter: StreamResampler
    private let systemConverter: StreamResampler
    private let output: ExtAudioFileRef
    private let onAudio: (ProcessedAudio) -> Void
    private var timer: DispatchSourceTimer?
    private var pendingMic: [Float] = []
    private var pendingSystem: [Float] = []
    private var processedFrames: Int64 = 0
    private var droppedFrames = 0

    init(captureRate: Double, outputURL: URL, onAudio: @escaping (ProcessedAudio) -> Void) throws {
        self.captureRate = captureRate
        let capacity = Int(captureRate) * 4  // 4 s of slack for the worker
        micRing = kk_ring_create(capacity)
        systemRing = kk_ring_create(capacity)
        guard let canceller = kk_echo_canceller_create(Int32(Self.rate)) else {
            throw CoreAudioError(status: kAudioHardwareUnspecifiedError, operation: "create WebRTC AEC3")
        }
        self.canceller = canceller
        frameSize = Int(kk_echo_canceller_frame_size(canceller))
        micConverter = try StreamResampler(from: captureRate, to: Self.rate)
        systemConverter = try StreamResampler(from: captureRate, to: Self.rate)
        output = try createMonoCAF(url: outputURL, sampleRate: Self.rate)
        self.onAudio = onAudio
    }

    /// Called on the IO thread. Never blocks. When the worker lags, both tracks are dropped
    /// together and replaced by silence later, so mic.aec.caf stays aligned with system.caf.
    func push(mic: UnsafePointer<Float>, system: UnsafePointer<Float>, frames: Int) {
        guard kk_ring_space(micRing) >= frames, kk_ring_space(systemRing) >= frames else {
            kk_ring_note_dropped(micRing, frames)
            return
        }
        kk_ring_write(micRing, mic, frames)
        kk_ring_write(systemRing, system, frames)
    }

    /// How many seconds the devices have recorded, which is what times in the tracks count from.
    /// Not to be asked after `finish()`.
    var recordedSeconds: Double { Double(kk_ring_received(micRing)) / captureRate }

    func start() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(50), leeway: .milliseconds(10))
        timer.setEventHandler { [weak self] in self?.drain(final: false) }
        timer.resume()
        self.timer = timer
    }

    /// Call after the producer has stopped. Processes what is left and closes the file.
    func finish() {
        timer?.cancel()
        queue.sync { drain(final: true) }
        ExtAudioFileDispose(output)
        kk_echo_canceller_destroy(canceller)
        kk_ring_destroy(micRing)
        kk_ring_destroy(systemRing)
        if droppedFrames > 0 { log.error("echo-cancel pipeline replaced \(self.droppedFrames) late capture frames with silence") }
    }

    private func drain(final: Bool) {
        let available = min(kk_ring_available(micRing), kk_ring_available(systemRing))
        var mic = [Float](repeating: 0, count: available)
        var system = [Float](repeating: 0, count: available)
        kk_ring_read(micRing, &mic, available)
        kk_ring_read(systemRing, &system, available)
        let dropped = kk_ring_take_dropped(micRing)
        if dropped > 0 {
            droppedFrames += dropped
            mic += [Float](repeating: 0, count: dropped)
            system += [Float](repeating: 0, count: dropped)
        }
        pendingMic += micConverter.convert(mic, final: final)
        pendingSystem += systemConverter.convert(system, final: final)

        let frames = min(pendingMic.count, pendingSystem.count) / frameSize * frameSize
        guard frames > 0 else { return }
        var cleaned = [Float](repeating: 0, count: frames)
        pendingMic.withUnsafeBufferPointer { micBuffer in
            pendingSystem.withUnsafeBufferPointer { systemBuffer in
                cleaned.withUnsafeMutableBufferPointer { out in
                    for start in stride(from: 0, to: frames, by: frameSize) {
                        kk_echo_canceller_process(canceller, systemBuffer.baseAddress! + start,
                                                  micBuffer.baseAddress! + start, out.baseAddress! + start)
                    }
                }
            }
        }
        let other = Array(pendingSystem.prefix(frames))
        pendingMic.removeFirst(frames)
        pendingSystem.removeFirst(frames)
        writeMono(output, cleaned)
        onAudio(ProcessedAudio(me: cleaned, other: other, startFrame: processedFrames))
        processedFrames += Int64(frames)
    }
}

/// Streaming sample-rate conversion of mono Float32 with AVAudioConverter.
final class StreamResampler {
    private let converter: AVAudioConverter
    private let inputFormat: AVAudioFormat
    private let outputFormat: AVAudioFormat

    init(from inputRate: Double, to outputRate: Double) throws {
        inputFormat = AVAudioFormat(standardFormatWithSampleRate: inputRate, channels: 1)!
        outputFormat = AVAudioFormat(standardFormatWithSampleRate: outputRate, channels: 1)!
        guard let converter = AVAudioConverter(from: inputFormat, to: outputFormat) else {
            throw CoreAudioError(status: kAudioConverterErr_FormatNotSupported, operation: "create resampler")
        }
        converter.sampleRateConverterQuality = AVAudioQuality.high.rawValue
        self.converter = converter
    }

    func convert(_ samples: [Float], final: Bool) -> [Float] {
        let ratio = outputFormat.sampleRate / inputFormat.sampleRate
        let capacity = AVAudioFrameCount(Double(samples.count) * ratio) + 1024
        var result: [Float] = []
        var supplied = false
        while true {
            let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity)!
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { _, inputStatus in
                if supplied || samples.isEmpty {
                    inputStatus.pointee = final ? .endOfStream : .noDataNow
                    return nil
                }
                supplied = true
                let input = AVAudioPCMBuffer(pcmFormat: self.inputFormat, frameCapacity: AVAudioFrameCount(samples.count))!
                input.frameLength = AVAudioFrameCount(samples.count)
                samples.withUnsafeBufferPointer { input.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
                inputStatus.pointee = .haveData
                return input
            }
            result += UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength))
            if status != .haveData || output.frameLength == 0 { break }
        }
        return result
    }
}

/// A mono 16-bit CAF written synchronously from Float32 samples.
func createMonoCAF(url: URL, sampleRate: Double) throws -> ExtAudioFileRef {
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
    try check(ExtAudioFileCreateWithURL(url as CFURL, kAudioFileCAFType, &fileFormat, nil,
                                        AudioFileFlags.eraseFile.rawValue, &ref), "create \(url.lastPathComponent)")
    try check(ExtAudioFileSetProperty(ref!, kExtAudioFileProperty_ClientDataFormat,
                                      UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &clientFormat),
              "set client format")
    return ref!
}

func writeMono(_ file: ExtAudioFileRef, _ samples: [Float]) {
    var samples = samples
    samples.withUnsafeMutableBufferPointer { buffer in
        var list = AudioBufferList(
            mNumberBuffers: 1,
            mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(buffer.count * 4), mData: buffer.baseAddress))
        let status = ExtAudioFileWrite(file, UInt32(buffer.count), &list)
        if status != noErr { log.error("write processed audio failed: \(status)") }
    }
}
