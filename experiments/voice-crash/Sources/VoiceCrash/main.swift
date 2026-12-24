import CoreML
import FluidAudio
import Foundation
import SpeakerCues

/// VoiceCrash <variant> <models> <track> <times>
/// Says "run" after each pass, so that whoever started it can count the passes before a crash (README.md).
let arguments = CommandLine.arguments
let variant = Set(arguments[1].split(separator: "+").map(String.init))
let models = URL(fileURLWithPath: arguments[2]), track = URL(fileURLWithPath: arguments[3]), times = Int(arguments[4])!

/// The part of Chunking.swift that the linked files of the app use.
enum AudioChunk { static let rate = 16_000.0 }

/// Lets one question at a time into Core ML, and still awaits the answers.
final class OneAtATime: MLModel, @unchecked Sendable {
    static let turn = DispatchSemaphore(value: 1)
    let model: MLModel

    init(_ model: MLModel) { self.model = model; super.init() }

    override var modelDescription: MLModelDescription { model.modelDescription }
    override func predictions(from batch: MLBatchProvider, options: MLPredictionOptions) throws -> MLBatchProvider {
        Self.turn.wait()
        defer { Self.turn.signal() }
        return try model.predictions(from: batch, options: options)
    }
    override func __prediction(fromFeatures input: MLFeatureProvider, options: MLPredictionOptions,
                               completionHandler: @escaping (MLFeatureProvider?, Error?) -> Void) {
        Self.turn.wait()
        model.__prediction(fromFeatures: input, options: options) { output, error in
            Self.turn.signal()
            completionHandler(output, error)
        }
    }
}

func load(_ name: String) throws -> MLModel {
    let model = try VoiceSeparation.load(name, from: models, on: name == "FBank" || variant.contains("cpu") ? .cpuOnly : .all)
    return variant.contains("sync") ? SynchronousModel(model) : variant.contains("serial") ? OneAtATime(model) : model
}

/// One model alone, asked again as soon as it has answered: "same-<model>" with `await`, "rows-<model>"
/// with `await` and another number of rows each time, and "batch-<model>" with 32 questions at once.
func hammer(_ name: String, _ way: String) async throws {
    let model = try load(name), options = MLPredictionOptions()
    func question(rows: Int) throws -> MLFeatureProvider {
        try MLDictionaryFeatureProvider(dictionary: model.modelDescription.inputDescriptionsByName.mapValues { about in
            let array = try MLMultiArray(shape: [rows as NSNumber] + about.multiArrayConstraint!.shape.dropFirst(), dataType: .float32)
            let values = array.dataPointer.assumingMemoryBound(to: Float.self)
            for i in 0..<array.count { values[i] = Float(i % 97) / 97 }
            return array
        })
    }
    let one = try question(rows: 1), small = name == "PldaRho"
    switch way {
    case "batch": for _ in 0..<5 { _ = try model.predictions(from: MLArrayBatchProvider(array: Array(repeating: one, count: 32)), options: options) }
    case "same": for _ in 0..<(small ? 200 : 10) { _ = try await model.prediction(from: one, options: options) }
    default:
        for _ in 0..<(small ? 100 : 5) {
            _ = try await model.prediction(from: one, options: options)
            _ = try await model.prediction(from: question(rows: .random(in: 2...(small ? 32 : 8))), options: options)
        }
    }
}

/// As the app does it, and with "app" by the app's own code.
func tellVoicesApart() async throws -> [SpeakerCue] {
    if variant.contains("app") { return try await VoiceSeparation(models: models).voices(in: track, people: 2) }
    struct Parameters: Decodable {
        struct Tensors: Decodable { var psi: Tensor }
        struct Tensor: Decodable { var data_base64: Data }
        var tensors: Tensors
    }
    let parameters = try JSONDecoder().decode(Parameters.self, from: Data(contentsOf: models.appendingPathComponent("plda-parameters.json")))
    let psi = parameters.tensors.psi.data_base64.withUnsafeBytes { bytes in
        stride(from: 0, to: bytes.count - 3, by: 4).map { Double(bytes.loadUnaligned(fromByteOffset: $0, as: Float32.self)) }
    }
    var config = OfflineDiarizerConfig()
    config.clustering.minSpeakers = 2
    let diarizer = OfflineDiarizerManager(config: config)
    diarizer.initialize(models: OfflineDiarizerModels(
        segmentationModel: try load("Segmentation"), fbankModel: try load("FBank"), embeddingModel: try load("Embedding"),
        pldaRhoModel: try load("PldaRho"), pldaPsi: psi, compilationDuration: 0))
    var ids: [String: String] = [:]
    return try await diarizer.process(track).segments.sorted { $0.startTimeSeconds < $1.startTimeSeconds }.map { segment in
        let id = ids[segment.speakerId] ?? String(ids.count + 1)
        ids[segment.speakerId] = id
        return SpeakerCue(start: Double(segment.startTimeSeconds), end: Double(segment.endTimeSeconds), who: .voice(id), source: .voice)
    }
}

setvbuf(stdout, nil, _IOLBF, 0)
let alone = variant.first { $0.contains("-") }?.split(separator: "-").map(String.init)
for _ in 0..<times {
    let started = ContinuousClock.now
    var voices: [SpeakerCue] = []
    if let alone { try await hammer(alone[1], alone[0]) } else { voices = try await tellVoicesApart() }
    let took = (ContinuousClock.now - started) / .seconds(1)
    // The same for the same voices.
    let sum = voices.map { "\($0.voice!) \($0.start) \($0.end)" }.joined(separator: ",").utf8.reduce(UInt32(5381)) { $0 &* 33 &+ UInt32($1) }
    print("run \(took) \(voices.count) \(sum)")
}
