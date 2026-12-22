import Accelerate
import AVFoundation

let rate = 16_000.0  // The speech model's input rate; all processing happens here.

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

/// Reads any audio file as mono Float32 at `rate`.
func readMono16k(_ url: URL) -> [Float] {
    guard let file = try? AVAudioFile(forReading: url) else { fail("cannot open \(url.path)") }
    let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
    do { try file.read(into: input) } catch { fail("cannot read \(url.path): \(error)") }
    let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!
    let converter = AVAudioConverter(from: file.processingFormat, to: target)!
    converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue
    let capacity = AVAudioFrameCount(Double(input.frameLength) * rate / file.processingFormat.sampleRate) + 1024
    let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity)!
    var fed = false
    var error: NSError?
    converter.convert(to: output, error: &error) { _, status in
        if fed { status.pointee = .endOfStream; return nil }
        fed = true
        status.pointee = .haveData
        return input
    }
    if let error { fail("convert \(url.lastPathComponent): \(error)") }
    return Array(UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength)))
}

func writeWav(_ samples: [Float], to url: URL) {
    let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
    buffer.frameLength = AVAudioFrameCount(samples.count)
    samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
    do {
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    } catch { fail("write \(url.path): \(error)") }
}

func energy(_ x: ArraySlice<Float>) -> Float {
    var e: Float = 0
    x.withUnsafeBufferPointer { vDSP_svesq($0.baseAddress!, 1, &e, vDSP_Length($0.count)) }
    return e
}

func db(_ ratio: Float) -> Float { 10 * log10(max(ratio, 1e-12)) }

/// Lag (samples) by which `mic` trails `ref`, from the loudest second of `ref`.
func bulkDelay(mic: [Float], ref: [Float], maxLag: Int) -> Int {
    let window = Int(rate)
    var best = (start: maxLag, e: Float(0))
    var start = maxLag
    while start + window + maxLag < min(mic.count, ref.count) {
        let e = energy(ref[start..<start + window])
        if e > best.e { best = (start, e) }
        start += window / 4
    }
    var result = [Float](repeating: 0, count: 2 * maxLag + 1)
    mic.withUnsafeBufferPointer { m in
        ref.withUnsafeBufferPointer { r in
            vDSP_conv(m.baseAddress! + best.start - maxLag, 1, r.baseAddress! + best.start, 1,
                      &result, 1, vDSP_Length(result.count), vDSP_Length(window))
        }
    }
    var peak: Float = 0
    var index: vDSP_Length = 0
    vDSP_maxmgvi(result, 1, &peak, &index, vDSP_Length(result.count))
    return Int(index) - maxLag
}
