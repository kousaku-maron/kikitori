import AudioToolbox
import AVFoundation

/// Reads a whole audio file as mono Float32 at its own sample rate (first channel).
func readMonoTrack(_ url: URL) throws -> (samples: [Float], rate: Double) {
    let file = try AVAudioFile(forReading: url)
    guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else {
        return ([], file.processingFormat.sampleRate)
    }
    if file.length > 0 { try file.read(into: buffer) }
    let samples = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
    return (samples, file.processingFormat.sampleRate)
}

/// Block-wise access to mono tracks at 16 kHz, so a two-hour meeting never sits in memory.
enum Track16k {
    static let block: AVAudioFrameCount = 65_536

    /// `url` itself when it is already 16 kHz; otherwise a 16 kHz copy streamed into `scratch`.
    static func prepare(_ url: URL, scratch: URL) throws -> URL {
        let input = try AVAudioFile(forReading: url)
        guard input.processingFormat.sampleRate != AudioChunk.rate else { return url }
        let output = scratch.appendingPathComponent(url.deletingPathExtension().lastPathComponent + ".16k.caf")
        let file = try createMonoCAF(url: output, sampleRate: AudioChunk.rate)
        defer { ExtAudioFileDispose(file) }
        let resampler = try StreamResampler(from: input.processingFormat.sampleRate, to: AudioChunk.rate)
        let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: block)!
        while input.framePosition < input.length {
            try input.read(into: buffer, frameCount: block)
            let samples = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
            writeMono(file, resampler.convert(samples, final: input.framePosition >= input.length))
        }
        return output
    }

    /// Calls `body` with consecutive blocks of a 16 kHz track.
    static func forEachBlock(_ url: URL, _ body: ([Float]) throws -> Void) throws {
        let file = try AVAudioFile(forReading: url)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: block)!
        while file.framePosition < file.length {
            try file.read(into: buffer, frameCount: block)
            try body(Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))))
        }
    }

    /// 20 ms levels of the whole track (about 360,000 values for two hours).
    static func levels(_ url: URL) throws -> [Float] {
        var levels: [Float] = []
        var carry: [Float] = []
        try forEachBlock(url) { block in
            let samples = carry + block
            let whole = samples.count / SpeechActivity.frame * SpeechActivity.frame
            levels += SpeechActivity.frameLevels(samples[..<whole])
            carry = Array(samples[whole...])
        }
        return levels
    }

    static func read(_ url: URL, frames: Range<Int>) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        file.framePosition = AVAudioFramePosition(frames.lowerBound)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(frames.count))!
        try file.read(into: buffer, frameCount: AVAudioFrameCount(frames.count))
        return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
    }
}
