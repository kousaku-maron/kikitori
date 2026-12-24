// Modified by kikitori (see README.md).
import Foundation

/// One live buffered stream (matching `haas_asr.streaming.StreamSession`): push mono float32
/// audio at `config.sampleRate` as it arrives; each chunk is decoded once its right context
/// has arrived, and `text` is the finalized transcript so far.
///
/// A session is one utterance: it keeps all the audio pushed to it, so start a new session
/// for the next utterance (after a pause, for instance) instead of streaming without end.
///
/// Not thread-safe: drive a session from one task at a time, and do not call other methods
/// on its `HaasTranscriber` concurrently while `step()` runs.
public final class StreamSession {
    public let leftFrames: Int
    public let chunkFrames: Int
    public let rightFrames: Int
    public let sampleRate: Int
    public let samplesPerFrame: Int

    /// Audio a chunk waits for before it is decoded (compute time not included).
    public var latencySeconds: Double {
        Double((chunkFrames + rightFrames) * samplesPerFrame) / Double(sampleRate)
    }

    public private(set) var done = false
    public private(set) var timings = HaasTranscriber.Timings()

    private let frontend: MelFrontend
    private let encoder: Encoder
    private let tokenizer: Tokenizer
    private let speaker: [Float]?
    private let plainDecoder: DecoderSession
    private let boostDecoder: DecoderSession?
    private let guardState: StreamGuard?
    private let vocabulary: Vocabulary?
    /// The pieces once the stream has ended, with the listed words that only their sound gives away.
    private var ended: [TimedPiece]?

    private let leftSamples: Int
    private let chunkSamples: Int
    private let rightSamples: Int
    private let minBufferSamples: Int
    /// Chosen once per session from the full `(left + chunk + right)` window so a session
    /// never switches between `stream_fast` and `stream` (triggering a mid-stream load).
    private let useFastStream: Bool

    private var audio: [Float] = []
    private var decoded = 0
    private var heard = 0
    private var hasSpeechSoFar = false
    private var plainLabels: [Int] = []
    private var boostLabels: [Int] = []

    init(
        config: ModelConfig, frontend: MelFrontend, encoder: Encoder, decoder: Decoder,
        tokenizer: Tokenizer, left: Int, chunk: Int, right: Int, mode: Int,
        speaker: [Float]?, vocabulary: Vocabulary?, boost: BoostingTree?
    ) {
        self.leftFrames = left
        self.chunkFrames = chunk
        self.rightFrames = right
        self.sampleRate = config.sampleRate
        self.samplesPerFrame = config.mel.hop * config.subsampling
        self.leftSamples = left * samplesPerFrame
        self.chunkSamples = chunk * samplesPerFrame
        self.rightSamples = right * samplesPerFrame
        self.minBufferSamples = 2 * config.mel.hop
        let maxMel = (left + chunk + right) * config.subsampling
        self.useFastStream = encoder.canUseFastStream(frames: maxMel, right: right)
        self.frontend = frontend
        self.encoder = encoder
        self.tokenizer = tokenizer
        self.speaker = speaker
        self.plainDecoder = decoder.makeSession(mode: mode, boost: nil)
        if let vocabulary, let boost {
            self.boostDecoder = decoder.makeSession(mode: mode, boost: boost)
            self.guardState = StreamGuard(vocabulary: vocabulary)
            self.vocabulary = vocabulary
        } else {
            self.boostDecoder = nil
            self.guardState = nil
            self.vocabulary = nil
        }
    }

    /// Appends 16 kHz mono float32 samples.
    public func push(_ samples: [Float]) throws {
        if done { throw HaasError.invalidInput("the stream has ended") }
        audio.append(contentsOf: samples)
    }

    /// Whether the next chunk and its right context have arrived (and more audio).
    public var ready: Bool {
        !done && audio.count > decoded + chunkSamples + rightSamples
    }

    /// Decodes the next chunk (with `final: true`, at the end of the audio: the rest).
    /// Returns whether a step ran.
    @discardableResult
    public func step(final: Bool = false) async throws -> Bool {
        let total = audio.count
        let end = decoded + chunkSamples + rightSamples
        let last = end >= total
        if done || total <= decoded || (last && !final) { return false }

        let start = max(0, decoded - leftSamples)
        let stop = min(end, total)
        let leftF = (decoded - start) / samplesPerFrame

        if stop - start >= minBufferSamples {
            var t0 = ContinuousClock.now
            let mel = try frontend.features(Array(audio[start..<stop]))
            timings.frontend += seconds(since: t0)

            try await encoder.prepareStream(fast: useFastStream)  // a first load is not encoder time
            t0 = ContinuousClock.now
            let encoded = try await encoder.encodeStream(
                mel: mel.values, frames: mel.frames,
                left: leftFrames, chunk: chunkFrames, right: rightFrames, offset: leftF,
                speaker: speaker, useFast: useFastStream)
            timings.encoder += seconds(since: t0)

            let avail = max(0, encoded.frames - leftF)
            let toDecode = last ? avail : min(chunkFrames, avail)
            t0 = ContinuousClock.now
            if toDecode > 0 {
                plainDecoder.decodeChunk(
                    projected: encoded.projected, frameOffset: leftF, frames: toDecode, labels: &plainLabels)
                if let boostDecoder {
                    boostDecoder.decodeChunk(
                        projected: encoded.projected, frameOffset: leftF, frames: toDecode, labels: &boostLabels)
                }
            }
            if let guardState {
                if !hasSpeechSoFar && stop > heard {
                    hasSpeechSoFar = BoostingGuard.hasSpeech(audio[heard..<stop], sampleRate: sampleRate)
                }
                heard = max(heard, stop)
                if last {
                    guardState.finish(plain: plainLine, boosted: boostedLine, speech: hasSpeechSoFar)
                } else {
                    guardState.update(plain: plainLine, boosted: boostedLine, speech: hasSpeechSoFar)
                }
            }
            timings.decoder += seconds(since: t0)
        } else if let guardState, last {
            guardState.finish(plain: plainLine, boosted: boostedLine, speech: hasSpeechSoFar)
        }

        decoded = last ? total : decoded + chunkSamples
        done = last
        return true
    }

    /// Decodes everything pushed so far, ending the stream; returns the final text. Only here is a
    /// listed word looked for by its sound, so that the text only grows until then.
    public func flush() async throws -> String {
        while try await step(final: true) {}
        done = true
        if let guardState, decoded == 0 {
            guardState.finish(plain: TimedLine(), boosted: TimedLine(), speech: false)
        }
        if ended == nil, let vocabulary { ended = SoundMatcher(vocabulary).written(pieces) }
        return text
    }

    /// The finalized transcript so far.
    public var text: String {
        if let ended { return ended.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines) }
        if let guardState { return guardState.text.trimmingCharacters(in: .whitespacesAndNewlines) }
        return tokenizer.text(plainLabels)
    }

    /// The pieces of `text` with their times from the start of the stream, as `transcribeTimed`
    /// gives them.
    public var pieces: [TimedPiece] {
        if let ended { return ended }
        let secondsPerFrame = Double(samplesPerFrame) / Double(sampleRate)
        if let guardState {
            return guardState.line.pieces.map {
                TimedPiece(text: $0.text, start: $0.start * secondsPerFrame, end: $0.end * secondsPerFrame)
            }
        }
        return tokenizer.pieces(plainLabels, spans: plainDecoder.spans).map {
            TimedPiece(text: $0.text, start: Double($0.span.lowerBound) * secondsPerFrame, end: Double($0.span.upperBound) * secondsPerFrame)
        }
    }

    private var plainLine: TimedLine {
        TimedLine(pieces: tokenizer.pieces(plainLabels, spans: plainDecoder.spans)) { .plain($0) }
    }

    private var boostedLine: TimedLine {
        TimedLine(pieces: tokenizer.pieces(boostLabels, spans: boostDecoder?.spans ?? [])) { .boosted($0) }
    }
}
