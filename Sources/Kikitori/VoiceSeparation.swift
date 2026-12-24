import CoreML
import FluidAudio
import Foundation
import SpeakerCues

/// Tells the voices of a finished recording apart, entirely on this Mac (docs/voice-separation.md).
/// The result says which voice spoke when; `SpeakerNamer` finds out whose it is.
struct VoiceSeparation {
    let models: URL

    /// The models in the app, or nil in a build without them.
    static var bundled: VoiceSeparation? {
        guard let models = Bundle.main.resourceURL?.appendingPathComponent("VoiceModels"),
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

    /// Makes the voiceprint of any stretch of the track.
    @Sendable func voiceprints(of track: URL) throws -> KnownVoices.Print {
        let printer = try Voiceprinter(models: models, track: track)
        return { start, end in try? printer.print(from: start, to: end) }
    }

    /// FluidAudio's own loader would download models it does not find, and this app must not.
    private func loadModels() throws -> OfflineDiarizerModels {
        let started = Date()
        func model(_ name: String, on units: MLComputeUnits = .all) throws -> MLModel {
            SynchronousModel(try Self.load(name, from: models, on: units))
        }
        return OfflineDiarizerModels(
            segmentationModel: try model("Segmentation"), fbankModel: try model("FBank", on: .cpuOnly),
            embeddingModel: try model("Embedding"), pldaRhoModel: try model("PldaRho"),
            pldaPsi: try JSONDecoder().decode(Parameters.self, from: Data(contentsOf: models.appendingPathComponent("plda-parameters.json"))).psi,
            compilationDuration: Date().timeIntervalSince(started))
    }

    static func load(_ name: String, from models: URL, on units: MLComputeUnits = .all) throws -> MLModel {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = units
        return try MLModel(contentsOf: models.appendingPathComponent("\(name).mlmodelc"), configuration: configuration)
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
