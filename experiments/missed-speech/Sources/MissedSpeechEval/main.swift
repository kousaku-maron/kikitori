import AVFoundation
import HaasCoreML
import MeetingCore
import SpeakerCues

// MissedSpeechEval <model folder> <16 kHz mono wav>...
// Writes <name>.pieces.json beside each file: what the model wrote at once, and what was added by
// listening again. TERMS=written:reading,... gives it a dictionary.

/// Chunking.swift is the app's own, and takes the rate from here.
enum EchoCancelPipeline { static let rate = 16_000.0 }

struct Piece: Codable { var text: String, start: Double, end: Double }
struct Result: Codable { var first: [Piece] = [], added: [[Piece]] = [], heardAgain = 0 }

let arguments = CommandLine.arguments
let terms = try ProcessInfo.processInfo.environment["TERMS"].map { list in
    try Vocabulary(list.split(separator: ",").map { term in
        let parts = term.split(separator: ":").map(String.init)
        return (parts[0], [parts[1]])
    })
}
let model = try await HaasTranscriber.load(directory: URL(fileURLWithPath: arguments[1]), computeUnits: .cpuAndNeuralEngine, windows: [1008, 3008])
try await model.prepare()

func seconds(_ work: () async throws -> Void) async rethrows -> Double {
    let started = ContinuousClock.now
    try await work()
    return (ContinuousClock.now - started) / .seconds(1)
}

var audio = 0.0, once = 0.0, again = 0.0, listenings = 0
for path in arguments.dropFirst(2) {
    let url = URL(fileURLWithPath: path), file = try AVAudioFile(forReading: url)
    let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
    try file.read(into: buffer)
    precondition(file.processingFormat.sampleRate == AudioChunk.rate)
    let track = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
    var result = Result()
    for frames in FinalSplitter.split(levels: SpeechActivity.frameLevels(track[...])) {
        let samples = Array(track[frames]), offset = Double(frames.lowerBound) / AudioChunk.rate
        func listen(_ range: Range<Double>) async throws -> [TimedText] {
            let part = samples[Int(range.lowerBound * AudioChunk.rate)..<min(Int(range.upperBound * AudioChunk.rate), samples.count)]
            return try await model.transcribeTimed(Array(part), mode: "intended", vocabulary: terms)
                .map { TimedText(text: $0.text, start: range.lowerBound + $0.start, end: range.lowerBound + $0.end) }
        }
        var first: [TimedText] = [], all: [TimedText] = []
        audio += Double(samples.count) / AudioChunk.rate
        once += try await seconds { first = try await listen(0..<Double(samples.count) / AudioChunk.rate) }
        try await again += seconds {
            let speech = SpeechActivity.speechFrames(SpeechActivity.frameLevels(samples[...]))
            let filled = await MissedSpeech.filled(first, speech: speech, frame: Double(SpeechActivity.frame) / AudioChunk.rate) {
                result.heardAgain += 1
                return try await listen($0)
            }
            if let error = filled.error { throw error }
            all = filled.pieces
        }
        func onTrack(_ piece: TimedText) -> Piece { Piece(text: piece.text, start: offset + piece.start, end: offset + piece.end) }
        result.first += first.map(onTrack)
        var next = 0, isAdding = false
        for piece in all {
            if next < first.count, piece == first[next] {
                (next, isAdding) = (next + 1, false)
            } else {
                if !isAdding { result.added.append([]) }
                result.added[result.added.count - 1].append(onTrack(piece))
                isAdding = true
            }
        }
        precondition(next == first.count, "a piece of the first text is gone")
    }
    listenings += result.heardAgain
    try JSONEncoder().encode(result).write(to: url.deletingPathExtension().appendingPathExtension("pieces.json"))
}
print(String(format: "%.0f s of audio: %.1f s at once, %.1f s for %d listenings again", audio, once, again, listenings))
