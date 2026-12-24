import Foundation
import HaasCoreML
import MeetingCore
import os
import SpeakerCues

/// Transcribes on this Mac. Nothing leaves it.
struct HaasTranscriber: Transcriber {
    let engine: HaasEngine
    let model = HaasModel.name
    /// Haas writes either every sound (`verbatim`, its default) or what the speaker meant, without
    /// 「えーと」 and most restarts. The live text and the final pass write the same way.
    static let mode = "intended"
    /// The user's terms, as they were when the transcriber was made.
    let vocabulary: Vocabulary?

    init(engine: HaasEngine, terms: [Term] = []) {
        self.engine = engine
        vocabulary = Vocabulary(terms)
    }

    /// The text of the model, as people read it.
    var written: @Sendable (String) -> String {
        let terms = vocabulary?.words.map(\.written) ?? []
        return { Spacing.closed($0, keeping: terms) }
    }

    func prepare() async throws {
        do {
            try await engine.warmUp()
        } catch {
            throw TranscriptionError.modelFailed(ErrorWords.phrase(for: error) ?? "\(error)")
        }
    }

    func transcribe(_ chunk: AudioChunk) async throws -> ChunkText {
        let pieces = try await Self.pieces(of: chunk) { [engine, vocabulary] samples in
            try await engine.run { try await $0.transcribeTimed(samples, mode: Self.mode, vocabulary: vocabulary) }
        }
        return HaasLines.text(pieces, written: written)
    }

    /// What `listen` writes for the chunk, and then for the places it left out. It gets nothing from
    /// outside the chunk, so nothing the user said while muted either (`FinalSplitter`).
    static func pieces(of chunk: AudioChunk, listen: ([Float]) async throws -> [TimedPiece]) async throws -> [TimedPiece] {
        func heard(from start: Int, to end: Int) async throws -> [TimedText] {
            let offset = Double(start) / AudioChunk.rate
            return try await listen(Array(chunk.samples[start..<end])).map { TimedText(text: $0.text, start: offset + $0.start, end: offset + $0.end) }
        }
        let first = try await heard(from: 0, to: chunk.samples.count)
        let speech = SpeechActivity.speechFrames(SpeechActivity.frameLevels(chunk.samples[...]))
        let all = await MissedSpeech.filled(first, speech: speech, frame: Double(SpeechActivity.frame) / AudioChunk.rate) { range in
            try await heard(from: Int(range.lowerBound * AudioChunk.rate), to: min(Int(range.upperBound * AudioChunk.rate), chunk.samples.count))
        }
        if let error = all.error { log.error("listening again failed: \(String(describing: error), privacy: .public)") }
        return all.pieces.map { TimedPiece(text: $0.text, start: $0.start, end: $0.end) }
    }
}

/// The loaded model. It takes one caller at a time, so work queues up here in order. It is loaded
/// on first use and leaves memory with the meeting it was made for.
actor HaasEngine {
    typealias Model = HaasCoreML.HaasTranscriber

    /// The input lengths to run, in hundredths of a second: 10 s for short turns, which takes a
    /// fifth of the time of 30 s, and 30 s for the rest.
    private static let windows = [1008, 3008]

    private let directory: URL
    private let use = HaasUse()
    private var model: Model?
    private var last: Task<Void, Never>?

    init(directory: URL) { self.directory = directory }

    func run<T: Sendable>(_ work: @escaping @Sendable (Model) async throws -> T) async throws -> T {
        let previous = last
        let task = Task {
            await previous?.value
            try Task.checkCancellation()
            return try await work(loaded())
        }
        last = Task { _ = await task.result }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    /// Loads what the final pass runs.
    func warmUp() async throws {
        try await run { try await $0.prepare() }
    }

    /// Has macOS compile everything the app runs, which takes it about 45 s the first time.
    func compile() async throws {
        try await run {
            try await $0.prepare()
            try await $0.prepare(streaming: true)
        }
    }

    private func loaded() async throws -> Model {
        if let model { return model }
        let started = ContinuousClock.now
        let loaded = try await Model.load(directory: directory, computeUnits: .cpuAndNeuralEngine, windows: Self.windows)
        log.info("haas loaded in \((ContinuousClock.now - started) / .seconds(1), format: .fixed(precision: 1)) s")
        model = loaded
        return loaded
    }
}

/// Counts the engines there are, so that the model is not deleted under one.
final class HaasUse: Sendable {
    private static let count = OSAllocatedUnfairLock(initialState: 0)
    static var isActive: Bool { count.withLock { $0 > 0 } }

    init() { Self.count.withLock { $0 += 1 } }
    deinit { Self.count.withLock { $0 -= 1 } }
}

/// Haas gives a stream of small pieces with times. This cuts them into lines, and gives the pieces as
/// words.
enum HaasLines {
    /// A silence this long between two pieces starts a new line.
    static let pause = 1.0
    /// A line this long also ends at a comma.
    static let long = 20.0

    static func text(_ pieces: [TimedPiece], written: (String) -> String = { Spacing.closed($0) }) -> ChunkText {
        var lines: [[TimedPiece]] = []
        for piece in pieces {
            guard var line = lines.popLast() else { lines = [[piece]]; continue }
            let last = line[line.count - 1]
            if isPunctuation(piece) {
                // With a time of its own, a 「。」 could get another name than its sentence.
                line[line.count - 1].text += piece.text
                lines.append(line)
            } else if endsLine(last, startedAt: line[0].start) || piece.start - last.end >= pause {
                lines += [line, [piece]]
            } else {
                lines.append(line + [piece])
            }
        }
        return ChunkText(
            lines: lines.map { TimedText(text: written($0.map(\.text).joined()), start: $0[0].start, end: $0[$0.count - 1].end) },
            words: lines.joined().map { TimedText(text: $0.text, start: $0.start, end: $0.end) })
    }

    /// The pieces as words, each with the punctuation after it.
    static func words(_ pieces: [TimedPiece]) -> [TimedText] {
        pieces.reduce(into: []) { words, piece in
            if isPunctuation(piece), !words.isEmpty {
                words[words.count - 1].text += piece.text
            } else {
                words.append(TimedText(text: piece.text, start: piece.start, end: piece.end))
            }
        }
    }

    private static func endsLine(_ piece: TimedPiece, startedAt start: Double) -> Bool {
        guard let last = piece.text.last else { return false }
        return "。？！?!".contains(last) || ("、,".contains(last) && piece.end - start > long)
    }

    private static func isPunctuation(_ piece: TimedPiece) -> Bool {
        !piece.text.isEmpty && piece.text.allSatisfy { "。、？！?!,.".contains($0) }
    }
}
