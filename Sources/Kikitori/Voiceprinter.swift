import AVFoundation
import CoreML

/// What a stretch of the others' track sounds like: numbers that are alike when the same person speaks
/// (docs/voice-separation.md). It uses two of the models of `VoiceSeparation`.
final class Voiceprinter {
    private let filterbank: MLModel
    private let embedding: MLModel
    private let audio: MLMultiArray
    private let weights: MLMultiArray
    private let track: AVAudioFile
    private let buffer: AVAudioPCMBuffer
    /// The features of the last window: stretches close to each other share it.
    private var last: (start: Int, features: MLMultiArray)?

    /// `track` is mono at 16 kHz.
    init(models: URL, track: URL) throws {
        filterbank = try VoiceSeparation.load("FBank", from: models, on: .cpuOnly)
        embedding = try VoiceSeparation.load("Embedding", from: models)
        audio = try Self.input("audio", of: filterbank)
        weights = try Self.input("weights", of: embedding)
        self.track = try AVAudioFile(forReading: track)
        buffer = AVAudioPCMBuffer(pcmFormat: self.track.processingFormat, frameCapacity: AVAudioFrameCount(audio.count))!
    }

    /// The voiceprint of a stretch, in seconds, at unit length. nil when it is too short to have one.
    func print(from start: Double, to end: Double) throws -> [Float]? {
        let rate = AudioChunk.rate, window = audio.count
        let end = min(end, start + Double(window) / rate)
        let first = Self.windowStart(from: Int(start * rate), to: Int(end * rate), length: window)
        let values = weights.dataPointer.assumingMemoryBound(to: Float.self)
        var used = 0
        for i in 0..<weights.count {
            let time = (Double(first) + (Double(i) + 0.5) * Double(window) / Double(weights.count)) / rate
            values[i] = time >= start && time < end ? 1 : 0
            used += Int(values[i])
        }
        guard used > 2 else { return nil }
        let output = try embedding.prediction(from: MLDictionaryFeatureProvider(dictionary: [
            "fbank_features": try features(at: first), "weights": weights,
        ]))
        guard let name = output.featureNames.first, let array = output.featureValue(for: name)?.multiArrayValue else { return nil }
        let print = (0..<array.count).map { array[$0].floatValue }
        let length = print.reduce(0) { $0 + $1 * $1 }.squareRoot()
        return length > 0 && length.isFinite ? print.map { $0 / length } : nil
    }

    /// On a grid, so that the next stretch often falls into the same window, unless this one is long.
    private static func windowStart(from start: Int, to end: Int, length: Int) -> Int {
        let step = length / 4, centered = (start + end - length) / 2
        return end - start > length / 2 ? centered : Int((Double(centered) / Double(step)).rounded()) * step
    }

    private func features(at start: Int) throws -> MLMultiArray {
        if let last, last.start == start { return last.features }
        let samples = audio.dataPointer.assumingMemoryBound(to: Float.self)
        for i in 0..<audio.count { samples[i] = 0 }
        let from = max(start, 0)
        if from < track.length {
            track.framePosition = AVAudioFramePosition(from)
            try track.read(into: buffer, frameCount: AVAudioFrameCount(audio.count - (from - start)))
            for i in 0..<Int(buffer.frameLength) { samples[from - start + i] = buffer.floatChannelData![0][i] }
        }
        let output = try filterbank.prediction(from: MLDictionaryFeatureProvider(dictionary: ["audio": audio]))
        guard let features = output.featureValue(for: "fbank_features")?.multiArrayValue else { throw CocoaError(.featureUnsupported) }
        last = (start, features)
        return features
    }

    /// An empty input of the model, for one window at a time.
    private static func input(_ name: String, of model: MLModel) throws -> MLMultiArray {
        guard var shape = model.modelDescription.inputDescriptionsByName[name]?.multiArrayConstraint?.shape else {
            throw CocoaError(.featureUnsupported)
        }
        shape[0] = 1
        return try MLMultiArray(shape: shape, dataType: .float32)
    }
}
