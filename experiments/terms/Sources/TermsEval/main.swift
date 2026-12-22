import AVFoundation
import CryptoKit
import Foundation
import HaasCoreML

// TermsEval <model folder> [--live] [--short] [--reading none|hiragana|katakana] [term count ...]
//
// Speaks the sentences of Words.swift with `say` into files, transcribes them with lists of
// different lengths and kinds of readings, and prints what the lists did. Nothing is played.
// `--live` also runs the text that is written while recording, on every third sentence.

struct Clip { var text: String; var term: String?; var samples: [Float] }

/// How the reading of a term is given to the model.
enum Reading: String, CaseIterable {
    case none, hiragana, katakana

    func vocabulary(_ terms: [(written: String, reading: String)]) throws -> Vocabulary? {
        guard !terms.isEmpty else { return nil }
        return try Vocabulary(terms.map { term in
            switch self {
            case .none: (term.written, [])
            case .hiragana: (term.written, [term.reading])
            case .katakana: (term.written, [term.reading.applyingTransform(.hiraganaToKatakana, reverse: false)!])
            }
        })
    }
}

/// Keeps the files, so that the next run hears the same.
func speak(_ text: String, voice: String, in folder: URL) throws -> [Float] {
    let name = SHA256.hash(data: Data("\(voice) \(text)".utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    let file = folder.appendingPathComponent("\(name).wav")
    if !FileManager.default.fileExists(atPath: file.path) {
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-v", voice, "-o", file.path, "--data-format=LEI16@16000", text]
        try say.run()
        say.waitUntilExit()
    }
    let audio = try AVAudioFile(forReading: file)
    let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: AVAudioFrameCount(audio.length))!
    try audio.read(into: buffer)
    return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
}

/// The text of a clip as the live session writes it, how long after its sound each character came
/// on average (in audio time), and the time the steps took.
func live(_ samples: [Float], model: HaasTranscriber, vocabulary: Vocabulary?) async throws -> (text: String, delay: Double, spent: Double, pieces: [TimedPiece]) {
    let session = try LiveSession(transcriber: model, mode: "intended", vocabulary: vocabulary, phrases: PhraseConfig(pauseSeconds: 0.8))
    var shown: [Double] = [], spent = 0.0, before = ""
    let padded = samples + [Float](repeating: 0, count: 24_000)
    for start in stride(from: 0, to: padded.count, by: 1600) {
        try session.push(Array(padded[start..<min(start + 1600, padded.count)]))
        let began = ContinuousClock.now
        while try await session.step() {}
        spent += (ContinuousClock.now - began) / .seconds(1)
        let text = session.text
        if !text.hasPrefix(before) { print("REWRITTEN: \(before) -> \(text)") }
        before = text
        shown += [Double](repeating: Double(start + 1600) / 16_000, count: text.count - shown.count)
    }
    let text = try await session.flush()
    let pieces = session.phrases.flatMap(\.pieces)
    let heard = pieces.flatMap { piece in [Double](repeating: piece.end, count: piece.text.count) }
    let late = zip(shown, heard).map { $0 - $1 }
    return (text, late.isEmpty ? 0 : late.reduce(0, +) / Double(late.count), spent, pieces)
}

func inOrder(_ pieces: [TimedPiece]) -> Bool {
    zip(pieces, pieces.dropFirst()).allSatisfy { $0.end <= $1.start + 1e-9 } && pieces.allSatisfy { $0.start <= $0.end }
}

var arguments = Array(CommandLine.arguments.dropFirst())
guard !arguments.isEmpty else { fatalError("TermsEval <model folder> [--live] [--short] [--reading none|hiragana|katakana] [term count ...]") }
let folder = arguments.removeFirst()
let runsLive = arguments.contains("--live")
let readings = arguments.firstIndex(of: "--reading").flatMap { Reading(rawValue: arguments[$0 + 1]) }.map { [$0] } ?? Reading.allCases
/// Uses the names whose reading is an everyday word in place of the usual ones.
let isShort = arguments.contains("--short")
let said = isShort ? shortTerms : spokenTerms
let counts = isShort ? [shortTerms.count] : arguments.contains { Int($0) != nil } ? arguments.compactMap(Int.init) : [5, 20, 50, 100, 300]
let showsAll = ProcessInfo.processInfo.environment["TERMS_SHOW"] != nil
setvbuf(stdout, nil, _IOLBF, 0)

let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-terms")
try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
let voices = ["Kyoko", "Flo (Japanese (Japan))", "Reed (Japanese (Japan))"]
var lines: [(text: String, term: String?, spoken: String, voice: String)] = []
for (i, term) in said.enumerated() {
    let reading = term.reading.applyingTransform(.hiraganaToKatakana, reverse: false)!
    for (j, carrier) in carriers.enumerated() {
        lines.append((carrier, term.written, carrier.replacingOccurrences(of: "%", with: reading), voices[(i + j) % voices.count]))
    }
}
for (i, text) in (isShort ? shortOrdinary : ordinary).enumerated() { lines.append((text, nil, text, voices[i % voices.count])) }
var spoken = [[Float]](repeating: [], count: lines.count)
for start in stride(from: 0, to: lines.count, by: 4) {
    try await withThrowingTaskGroup(of: (Int, [Float]).self) { group in
        for i in start..<min(start + 4, lines.count) {
            let line = lines[i]
            group.addTask { (i, try speak(line.spoken, voice: line.voice, in: scratch)) }
        }
        for try await (i, samples) in group { spoken[i] = samples }
    }
}
var clips = zip(lines, spoken).map { Clip(text: $0.text, term: $0.term, samples: $1) }
var seed = SystemRandomNumberGenerator()
clips.append(Clip(text: "(silence)", samples: [Float](repeating: 0, count: 160_000)))
for level in [Float(0.003), 0.02, 0.05] {
    clips.append(Clip(text: "(noise)", samples: (0..<160_000).map { _ in Float.random(in: -level...level, using: &seed) }))
}
// What the final pass gets: about half a minute at once.
var long: [[Float]] = [[]]
for clip in clips {
    if long[long.count - 1].count + clip.samples.count > 27 * 16_000 { long.append([]) }
    long[long.count - 1] += clip.samples + [Float](repeating: 0, count: 8000)
}
let longSeconds = Double(long.map(\.count).reduce(0, +)) / 16_000

let model = try await HaasTranscriber.load(directory: URL(fileURLWithPath: folder), computeUnits: .cpuAndNeuralEngine, windows: [1008, 3008])
try await model.prepare()
if runsLive { try await model.prepare(streaming: true) }

struct Row { var final: [String] = []; var live: [String?] = []; var finalTime = 0.0; var liveTime = 0.0; var delay = 0.0; var ordered = true }

func run(_ vocabulary: Vocabulary?) async throws -> Row {
    var row = Row()
    for (i, clip) in clips.enumerated() {
        let pieces = try await model.transcribeTimed(clip.samples, mode: "intended", vocabulary: vocabulary)
        row.final.append(pieces.map(\.text).joined().trimmingCharacters(in: .whitespaces))
        row.ordered = row.ordered && inOrder(pieces)
        guard runsLive, i % 3 == 0 else { row.live.append(nil); continue }  // the steps run in real chunks, which takes long
        let stream = try await live(clip.samples, model: model, vocabulary: vocabulary)
        row.live.append(stream.text.trimmingCharacters(in: .whitespaces))
        row.liveTime += stream.spent
        row.delay += stream.delay / Double((clips.count + 2) / 3)
        row.ordered = row.ordered && inOrder(stream.pieces)
    }
    for round in 0..<2 {
        let began = ContinuousClock.now
        for samples in long { row.ordered = inOrder(try await model.transcribeTimed(samples, mode: "intended", vocabulary: vocabulary)) && row.ordered }
        let took = (ContinuousClock.now - began) / .seconds(1)
        row.finalTime = round == 0 ? took : min(row.finalTime, took)
    }
    return row
}

let seconds = Double(clips.map(\.samples.count).reduce(0, +)) / 16_000
print("\(clips.count) clips, \(Int(seconds)) s; final pass over \(Int(longSeconds)) s")
_ = try await model.transcribeTimed(long[0], mode: "intended")  // warms up
let base = try await run(nil)
print("| terms | reading | final hits | final false | final changed | final cut | live hits | live false | live changed | live cut | final s | live s | live delay | in order |")
print("|---|---|---|---|---|---|---|---|---|---|---|---|---|---|")
func report(_ count: Int, _ reading: String, _ row: Row, _ list: [(written: String, reading: String)]) {
    func score(_ all: [String?], _ plainTexts: [String?]) -> String {
        let listed = Set(list.map(\.written))
        var hits = 0, spoken = 0, wrong = 0, changed = 0, cut = 0
        for (i, clip) in clips.enumerated() {
            guard let text = all[i], let plain = plainTexts[i] else { continue }
            let here = clip.term.map(listed.contains) ?? false
            if here { spoken += 1; if text.contains(clip.term!) { hits += 1 } }
            let rest = clip.term.map { text.replacingOccurrences(of: $0, with: "") } ?? text
            let others = listed.filter { $0 != clip.term && rest.contains($0) && !plain.contains($0) }
            wrong += others.count
            // The end of the sentence, which a word must not swallow.
            let end = clip.text.dropLast().suffix(4)
            let isCut = plain.contains(end) && !text.contains(end)
            if isCut { cut += 1 }
            if !here, text != plain { changed += 1 }
            if isCut || !others.isEmpty || (!here && text != plain) || (showsAll && here && !text.contains(clip.term!)) {
                FileHandle.standardError.write(Data("  [\(count) \(reading)] \(clip.term ?? "-") | \(plain) -> \(text)\n".utf8))
            }
        }
        return "\(hits)/\(spoken) | \(wrong) | \(changed) | \(cut)"
    }
    print("| \(count) | \(reading) | \(score(row.final, base.final)) | \(score(row.live, base.live)) | " + String(format: "%.2f | %.2f | %.2f", row.finalTime, row.liveTime, row.delay) + " | \(row.ordered) |")
}
report(0, "-", base, [])
let unlisted = zip(clips, base.final).filter { clip, text in clip.term.map(text.contains) ?? false }.count
print("without a list, \(unlisted)/\(said.count * carriers.count) of the terms are written as given")
for count in counts {
    for reading in readings {
        let list = isShort ? shortTerms : terms(count)
        report(count, reading.rawValue, try await run(try reading.vocabulary(list)), list)
    }
}
var usage = rusage()
getrusage(RUSAGE_SELF, &usage)
print("most memory: \(usage.ru_maxrss / 1_048_576) MB")
