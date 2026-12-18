import CoreML
import FluidAudio
import Foundation
import SpeakerCues

/// Tells the voices of a finished recording apart, entirely on this Mac (docs/voice-separation.md).
/// The result says which voice spoke when; `SpeakerNamer` finds out whose it is.
struct VoiceSeparation {
    let models: URL

    /// The models in the app, or nil when there are none (a build without them) or on macOS 14,
    /// where Core ML can crash the whole app while it runs them (an Apple bug fixed in macOS 15,
    /// github.com/FluidInference/FluidAudio/issues/878).
    static var bundled: VoiceSeparation? {
        guard #available(macOS 15, *),
              let models = Bundle.main.resourceURL?.appendingPathComponent("VoiceModels"),
              FileManager.default.fileExists(atPath: models.path) else { return nil }
        return VoiceSeparation(models: models)
    }

    /// `people` is how many are known to speak on the track. Without it, the clustering sometimes
    /// takes two people for one, above all in short recordings.
    func voices(in track: URL, people: Int) async throws -> [SpeakerCue] {
        var config = OfflineDiarizerConfig()
        config.clustering.minSpeakers = people
        let diarizer = OfflineDiarizerManager(config: config)
        diarizer.initialize(models: try loadModels())
        let segments: [TimedSpeakerSegment]
        do {
            segments = try await diarizer.process(track).segments
        } catch OfflineDiarizationError.noSpeechDetected {
            return []
        }
        // Numbered by who speaks first.
        var ids: [String: String] = [:]
        return segments.sorted { $0.startTimeSeconds < $1.startTimeSeconds }.map { segment in
            let id = ids[segment.speakerId] ?? String(ids.count + 1)
            ids[segment.speakerId] = id
            return SpeakerCue(start: Double(segment.startTimeSeconds), end: Double(segment.endTimeSeconds),
                              who: .voice(id), source: .voice)
        }
    }

    /// FluidAudio's own loader would download models it does not find, and this app must not.
    private func loadModels() throws -> OfflineDiarizerModels {
        func load(_ name: String, _ units: MLComputeUnits = .all) throws -> MLModel {
            let configuration = MLModelConfiguration()
            configuration.computeUnits = units
            return try MLModel(contentsOf: models.appendingPathComponent("\(name).mlmodelc"), configuration: configuration)
        }
        let started = Date()
        return OfflineDiarizerModels(
            segmentationModel: try load("Segmentation"), fbankModel: try load("FBank", .cpuOnly),
            embeddingModel: try load("Embedding"), pldaRhoModel: try load("PldaRho"),
            pldaPsi: try JSONDecoder().decode(Parameters.self, from: Data(contentsOf: models.appendingPathComponent("plda-parameters.json"))).psi,
            compilationDuration: Date().timeIntervalSince(started))
    }

    /// The one tensor of plda-parameters.json that the clustering needs: little-endian Float32.
    private struct Parameters: Decodable {
        struct Tensors: Decodable { var psi: Tensor }
        struct Tensor: Decodable { var data_base64: Data }
        var tensors: Tensors

        var psi: [Double] {
            tensors.psi.data_base64.withUnsafeBytes { bytes in
                stride(from: 0, to: bytes.count - 3, by: 4).map {
                    Double(Float(bitPattern: UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: $0, as: UInt32.self))))
                }
            }
        }
    }
}
