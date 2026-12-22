import Foundation
import HaasCoreML
import SpeakerCues

protocol Transcriber: Sendable {
    /// What transcript.json calls it.
    var model: String { get }
    /// Gets ready, or says why it cannot, before a whole meeting depends on it.
    func prepare() async throws
    /// Starts the text of a recording, which is written while people speak.
    func startLive() async throws -> LiveTracks
    /// Writes one chunk of a finished recording.
    func transcribe(_ chunk: AudioChunk) async throws -> ChunkText
}

extension Transcriber {
    func prepare() async throws {}
}

/// The text of one chunk. Times are from the start of the chunk.
struct ChunkText: Equatable {
    var lines: [TimedText] = []
    /// The same text in pieces of a few letters, to cut the lines where the speaker changes.
    var words: [TimedText] = []
}

enum TranscriptionError: Error, CustomStringConvertible {
    case missingModel
    case modelFailed(String)

    var description: String {
        switch self {
        case .missingModel: "文字起こしのモデルが、まだありません。"
        case .modelFailed(let reason): "文字起こしのモデルを動かせませんでした（\(reason)）。"
        }
    }
}

enum TranscriptionSettings {
    static let modelKey = "transcriptionModelID"

    /// Up to 0.7 the user chose between models, and some of them sent the recording to a service.
    /// There is one model now, and nothing reads this. It is for an older version opened later, which
    /// then does not send a meeting anywhere either.
    static func moveToHaas(in defaults: UserDefaults = .standard) { defaults.set(HaasModel.name, forKey: modelKey) }

    /// The transcriber to use, or the reason it is unavailable.
    static func makeTranscriber() -> Result<Transcriber, TranscriptionError> {
        if CommandLine.arguments.contains("--fake-transcriber") { return .success(FakeTranscriber()) }
        guard HaasModelFolder.current.isInstalled else { return .failure(.missingModel) }
        return .success(HaasTranscriber(engine: HaasEngine(directory: HaasModelFolder.current.installed), terms: TermStore().load().terms))
    }
}

/// Test transcriber (`--fake-transcriber`): needs no model; reports each chunk's time span and level.
struct FakeTranscriber: Transcriber {
    let model = "fake"

    func startLive() async throws -> LiveTracks { try LiveTracks(openStream: { SecondsStream() }) }

    func transcribe(_ chunk: AudioChunk) async throws -> ChunkText {
        try await Task.sleep(for: .milliseconds(300))
        let speech = SpeechActivity.speechSeconds(chunk.samples[...])
        let name = chunk.speaker == .me ? "じぶん" : "あいて"
        let text = String(format: "%@ %.0f秒 発話%.0f秒", name, chunk.duration, speech)
        let words = text.split(separator: " ")
        let length = chunk.duration / Double(words.count)
        return ChunkText(lines: [TimedText(text: text, start: 0, end: chunk.duration)], words: words.enumerated().map { i, word in
            TimedText(text: String(word), start: Double(i) * length, end: Double(i + 1) * length)
        })
    }

    /// Counts the seconds of a phrase.
    private final class SecondsStream: LiveStream {
        private var samples = 0
        private(set) var pieces: [TimedPiece] = []
        var text: String { pieces.map(\.text).joined() }
        var ready: Bool { samples >= (pieces.count + 1) * Int(AudioChunk.rate) }
        func push(_ samples: [Float]) { self.samples += samples.count }
        func step(final: Bool) -> Bool {
            guard ready else { return false }
            let second = pieces.count
            pieces.append(TimedPiece(text: "\(second + 1)秒、", start: Double(second), end: Double(second + 1)))
            return true
        }
        func flush() -> String {
            while step(final: true) {}
            return text
        }
    }
}
