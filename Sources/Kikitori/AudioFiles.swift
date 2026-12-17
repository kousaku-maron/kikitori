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
