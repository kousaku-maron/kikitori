import Foundation
import HaasCoreML
import SpeakerCues

/// A transcriber that can write while people speak, without waiting for a chunk to fill.
protocol StreamingTranscriber: Transcriber {
    func startLive() async throws -> LiveTracks
}

/// The text of both tracks while recording, a phrase at a time. What a phrase has written stays;
/// it only grows. A phrase ends at a pause, or after 30 s.
final class LiveTracks: @unchecked Sendable {
    struct Update: Sendable {
        /// The phrases that ended since the last update.
        var ended: [TranscriptSegment]
        /// The phrases still being spoken, at most one for each track.
        var open: [TranscriptSegment]
        /// The words of the other side's phrases, by the start of the phrase.
        var words: [Double: [TimedText]] = [:]
    }

    typealias Exclusively = @Sendable (@escaping @Sendable () async throws -> Void) async throws -> Void

    private let tracks: [(speaker: Speaker, session: LiveSession)]
    private let exclusively: Exclusively
    private var taken: [Speaker: Int] = [:]

    /// `openStream` starts the text of one phrase; `exclusively` runs a step while nothing else
    /// uses the model.
    init(openStream: @escaping () throws -> any LiveStream, exclusively: @escaping Exclusively = { try await $0() }) throws {
        tracks = try [Speaker.me, .other].map { speaker in
            (speaker, try LiveSession(method: .stream, sampleRate: Int(AudioChunk.rate), phrases: PhraseConfig(pauseSeconds: 0.8),
                                      read: { _ in "" }, openStream: openStream))
        }
        self.exclusively = exclusively
    }

    /// Takes the next audio and writes what it can. Call it from one task at a time.
    func advance(_ audio: LiveAudio) async throws -> Update {
        for (speaker, session) in tracks {
            guard speaker == .me else { try session.push(audio.other); continue }
            for piece in audio.me {
                switch piece {
                case .heard(let samples, _): try session.push(samples)
                case .muted(let count, _): try session.skip(count)
                }
            }
        }
        try await exclusively { [self] in
            for (_, session) in tracks { while try await session.step() {} }
        }
        var update = Update(ended: [], open: [])
        for (speaker, session) in tracks {
            update.ended += session.phrases[(taken[speaker] ?? 0)...].flatMap {
                Self.line(speaker, $0.text, from: $0.startSeconds, to: $0.endSeconds)
            }
            if speaker == .other {
                for phrase in session.phrases[(taken[speaker] ?? 0)...] { update.words[phrase.startSeconds] = HaasLines.words(phrase.pieces) }
                if !session.openText.isEmpty { update.words[session.segmenter.startSeconds] = HaasLines.words(session.openPieces) }
            }
            taken[speaker] = session.phrases.count
            update.open += Self.line(speaker, session.openText, from: session.segmenter.startSeconds,
                                     to: session.segmenter.receivedSeconds)
        }
        return update
    }

    private static func line(_ speaker: Speaker, _ text: String, from start: Double, to end: Double) -> [TranscriptSegment] {
        SegmentFilter.place([WhisperSegment(start: start, end: end, text: text, noSpeechProb: 0, avgLogprob: 0, compressionRatio: 1)],
                            speaker: speaker, offset: 0)
    }
}

@available(macOS 15, *)
extension HaasTranscriber: StreamingTranscriber {
    func startLive() async throws -> LiveTracks {
        do {
            let (engine, vocabulary) = (engine, vocabulary)
            return try await engine.run { model in
                try await model.prepare(streaming: true)
                return try LiveTracks(openStream: { try model.makeStreamSession(mode: Self.mode, vocabulary: vocabulary) }, exclusively: { work in
                    try await engine.run { _ in try await work() }
                })
            }
        } catch {
            throw TranscriptionError.localModelFailed("\(error)")
        }
    }
}

/// The lines of a live stream, with my lines that only repeat the others hidden.
struct LiveLines {
    /// Too old for a new line to repeat; kept apart so that a long meeting stays fast.
    private var settled: [TranscriptSegment] = []
    private var recent: [TranscriptSegment] = []
    private(set) var all: [TranscriptSegment] = []

    mutating func apply(_ update: LiveTracks.Update) {
        recent += update.ended
        let checked = EchoDeduper.apply(recent + update.open)
        all = settled + checked
        let latest = all.map(\.end).max() ?? 0
        let ended = checked.prefix(recent.count)
        settled += ended.filter { $0.end < latest - 60 }
        // The verdict on a line can still change while the other side's line grows.
        recent.removeAll { $0.end < latest - 60 }
    }
}
