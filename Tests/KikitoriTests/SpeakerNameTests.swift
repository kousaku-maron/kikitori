import AVFoundation
import MeetAX
import MeetModel
import SpeakerCues
import XCTest
@testable import Kikitori

/// Plays back readings instead of a browser.
private final class FakePage: MeetPageSource {
    var readings: [Reading?]
    var closed = false
    init(_ readings: [Reading?]) { self.readings = readings }
    func look() -> Reading? { readings.isEmpty ? nil : readings.removeFirst() }
    func close() { closed = true }
}

/// Returns one fixed result for the other side, and nothing for me.
private struct FixedTranscriber: Transcriber {
    let model = "fixed"
    let result: WhisperResult
    func transcribe(_ chunk: AudioChunk, wordTimes: Bool) async throws -> WhisperResult {
        guard chunk.speaker == .other else { return WhisperResult(segments: []) }
        return WhisperResult(segments: result.segments, words: wordTimes ? result.words : [])
    }
}

final class SpeakerNameTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-names-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    private let record = MeetingRecord(id: "x", state: .done, startedAt: Date(timeIntervalSince1970: 0), endedAt: nil,
                                       sampleRate: 16_000, devices: .init(mic: "m", system: "s"))

    private func page(_ lit: [String], _ i: Int) -> Reading {
        let people = ["Aoki", "Baba", "Chiba"]
        return Reading(participants: people, speaking: lit, me: "Chiba", inCall: true,
                       tiles: people.map { Tile(name: $0, bounds: nil) }, markers: [["\(i)"]])
    }

    private func speakersFile() throws -> String {
        try String(contentsOf: folder.appendingPathComponent(MeetingStore.speakersFileName), encoding: .utf8)
    }

    /// The whole way: readings while recording, speakers.jsonl, the final pass, and a correction
    /// that survives doing the final pass again.
    @MainActor
    func testNamesGoFromTheMeetingPageToTheTranscript() async throws {
        let readings = (0..<50).map { page($0 < 20 ? ["Aoki"] : ["Baba"], $0) } + Array(repeating: nil, count: 10)
        let source = FakePage(readings)
        let capture = SpeakerCapture(source: source, folder: folder, started: .now, knownSelf: nil)
        for i in 0..<60 { capture.look(at: Double(i) * 0.2) }
        XCTAssertEqual(SpeakerLog.decode(Data(try speakersFile().utf8)).count, 2, "written before the recording stops")
        XCTAssertEqual(capture.stop(duration: 12), "Chiba")
        XCTAssertTrue(source.closed)
        XCTAssertEqual(try speakersFile(), """
        {"end":4,"name":"Aoki","source":"ax","start":0.2}
        {"end":9.8,"name":"Baba","source":"ax","start":4}

        """)

        try writeTone(MeetingStore.micEchoCancelledFileName, seconds: 12, loud: false)
        try writeTone(MeetingStore.systemFileName, seconds: 12, loud: true)
        try MeetingStore.write(record, to: folder)
        let segment = { (start: Double, end: Double, text: String) in
            WhisperSegment(start: start, end: end, text: text, noSpeechProb: 0, avgLogprob: 0, compressionRatio: 1)
        }
        let transcriber = FixedTranscriber(result: WhisperResult(
            segments: [segment(1, 5, "終わりました。 次は何ですか？"), segment(10.5, 11.5, "聞こえますか")],
            words: [.init(word: "終わり", start: 1, end: 2), .init(word: "ました", start: 2, end: 3),
                    .init(word: "次は", start: 3.6, end: 4), .init(word: "何ですか", start: 4, end: 5),
                    .init(word: "聞こえますか", start: 10.5, end: 11.5)]))
        func finalPass() async throws -> Transcript {
            let transcript = try await FinalTranscription.run(folder: folder, meetingId: "x", transcriber: transcriber, progress: { _ in })
            try MeetingStore.write(transcript, record: record, to: folder)
            return transcript
        }
        let transcript = try await finalPass()
        XCTAssertEqual(transcript.visibleSegments.map(\.name), ["Aoki", "Baba", nil], "the page was hidden at the end")
        XCTAssertEqual(transcript.visibleSegments.map(\.text), ["終わりました。", "次は何ですか？", "聞こえますか"])

        try MeetingStore.renameSpeaker("Aoki", to: "青木", in: folder)
        XCTAssertEqual(MeetingStore.readTranscript(in: folder)?.speakerNames, ["青木", "Baba"])
        let markdown = try String(contentsOf: folder.appendingPathComponent(MeetingStore.transcriptMarkdownFileName), encoding: .utf8)
        XCTAssertTrue(markdown.contains("**青木**") && markdown.contains("**相手**") && !markdown.contains("Aoki"), markdown)
        let again = try await finalPass()
        XCTAssertEqual(again.speakerNames, ["青木", "Baba"])
    }

    /// The page was hidden half way. The voice Aoki spoke with before carries the name on, and a
    /// voice nobody was seen with stays 相手.
    func testANameReadFromTheScreenIsWrittenWithItsSource() throws {
        let readings = (0..<20).map { i in
            var reading = page(["Baba"], i)
            reading.bySignal = [.screen: ["Baba"]]
            return reading
        }
        let capture = SpeakerCapture(source: FakePage(readings), folder: folder, started: .now, knownSelf: nil)
        for i in 0..<20 { capture.look(at: Double(i) * 0.2) }
        _ = capture.stop(duration: 4)
        XCTAssertEqual(try speakersFile(), """
        {"end":3.8,"name":"Baba","source":"screen","start":0.2}

        """)
    }

    @MainActor
    func testAVoiceCarriesTheNameToWhereThePageWasHidden() async throws {
        let cues = [SpeakerCue(start: 0.5, end: 4, who: .person("Aoki"), source: .ax)]
        try MeetingStore.writeSpeakerCues(cues, to: folder)
        try writeTone(MeetingStore.micEchoCancelledFileName, seconds: 12, loud: false)
        try writeTone(MeetingStore.systemFileName, seconds: 12, loud: true)
        try MeetingStore.write(record, to: folder)
        let lines = [(1.0, 3.0, "始めます"), (6.0, 8.0, "次の話です"), (9.0, 11.0, "質問です")]
        let transcriber = FixedTranscriber(result: WhisperResult(
            segments: lines.map { .init(start: $0.0, end: $0.1, text: $0.2, noSpeechProb: 0, avgLogprob: 0, compressionRatio: 1) },
            words: lines.map { .init(word: $0.2, start: $0.0, end: $0.1) }))
        var runs: [Int] = []
        func finalPass() async throws -> [String?] {
            let transcript = try await FinalTranscription.run(
                folder: folder, meetingId: "x", transcriber: transcriber,
                separateVoices: { _, people in
                    runs.append(people)
                    return [("1", 0.0, 8.5), ("2", 8.8, 11.5)].map { SpeakerCue(start: $0.1, end: $0.2, who: .voice($0.0), source: .voice) }
                }, progress: { _ in })
            try MeetingStore.write(transcript, record: record, to: folder)
            return transcript.visibleSegments.map(\.name)
        }
        let first = try await finalPass()
        XCTAssertEqual(first, ["Aoki", "Aoki", nil])
        XCTAssertEqual(try speakersFile(), """
        {"end":4,"name":"Aoki","source":"ax","start":0.5}
        {"end":8.5,"source":"voice","start":0,"voice":"1"}
        {"end":11.5,"source":"voice","start":8.8,"voice":"2"}

        """)

        // A corrected name holds for the whole voice, and the voices are not separated again.
        try MeetingStore.renameSpeaker("Aoki", to: "青木", in: folder)
        let again = try await finalPass()
        XCTAssertEqual(again, ["青木", "青木", nil])
        XCTAssertEqual(runs, [1])
    }

    @MainActor
    func testNamesFromThePageSurviveAFailedSeparation() async throws {
        try MeetingStore.writeSpeakerCues([SpeakerCue(start: 0.5, end: 4, who: .person("Aoki"), source: .ax)], to: folder)
        try writeTone(MeetingStore.micEchoCancelledFileName, seconds: 12, loud: false)
        try writeTone(MeetingStore.systemFileName, seconds: 12, loud: true)
        let segment = WhisperSegment(start: 1, end: 3, text: "始めます", noSpeechProb: 0, avgLogprob: 0, compressionRatio: 1)
        let transcript = try await FinalTranscription.run(
            folder: folder, meetingId: "x", transcriber: FixedTranscriber(result: WhisperResult(segments: [segment])),
            separateVoices: { _, _ in throw CocoaError(.fileReadCorruptFile) }, progress: { _ in })
        XCTAssertEqual(transcript.visibleSegments.map(\.name), ["Aoki"])
    }

    @MainActor
    func testABlankNameGoesBackToOther() throws {
        let library = MeetingLibrary(root: folder, folderStore: MeetingFolderStore(directory: folder))
        let meeting = folder.appendingPathComponent("x")
        try FileManager.default.createDirectory(at: meeting, withIntermediateDirectories: true)
        try MeetingStore.write(record, to: meeting)
        let line = TranscriptSegment(speaker: .other, start: 0, end: 1, text: "はい", name: "Aoki")
        try MeetingStore.write(Transcript(meetingId: "x", pass: .final, model: "m", language: "ja", segments: [line]), record: record, to: meeting)
        library.refresh()
        let item = try XCTUnwrap(library.items.first)
        XCTAssertEqual(library.renameSpeaker("Aoki", to: " Baba\nKen ", in: item)?.speakerNames, ["Baba Ken"])
        XCTAssertEqual(library.renameSpeaker("Baba Ken", to: nil, in: item)?.speakerNames, [])
    }

    /// Aoki talks, then Baba starts and goes on. The live bubble of Baba's words is another one from
    /// the first letter.
    func testWhoSpeaksNowIsKnownBeforeTheyStop() {
        let capture = SpeakerCapture(source: FakePage((0..<40).map { page($0 < 20 ? ["Aoki"] : ["Baba"], $0) }),
                                     folder: folder, started: .now, knownSelf: nil)
        for i in 0..<25 { capture.look(at: Double(i) * 0.2) }
        XCTAssertEqual(capture.soFar.filter { $0.source == .ax }.map(\.name), ["Aoki", "Baba"])
        func bubbles(_ end: Double) -> Int {
            ChatLine.lines([TranscriptSegment(speaker: .other, start: 0, end: 3.4, text: "終わりました。"),
                            TranscriptSegment(speaker: .other, start: 3.6, end: end, text: "次は")], cues: capture.soFar).count
        }
        XCTAssertEqual(bubbles(4.8), 2)
        for i in 25..<40 { capture.look(at: Double(i) * 0.2) }
        XCTAssertEqual(bubbles(7.8), 2)
        capture.stop(duration: 8)
    }

    func testNothingIsWrittenWhenNobodyWasSeen() {
        let capture = SpeakerCapture(source: FakePage([]), folder: folder, started: .now, knownSelf: nil)
        for i in 0..<10 { capture.look(at: Double(i) * 0.2) }
        XCTAssertNil(capture.stop())
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent(MeetingStore.speakersFileName).path))
    }

    /// The shape Groq documents for `verbose_json` with both granularities.
    func testDecodesWordTimesAndReadsAReplyWithoutThem() throws {
        let segment = #"{"id":0,"start":0.1,"end":1,"text":" はい","no_speech_prob":0.1,"avg_logprob":-0.2,"compression_ratio":1.1,"tokens":[1]}"#
        let with = #"{"task":"transcribe","text":"はい","words":[{"word":"はい","start":0.1,"end":0.5}],"segments":[\#(segment)]}"#
        let result = try JSONDecoder().decode(WhisperResult.self, from: Data(with.utf8))
        XCTAssertEqual(result.words, [WhisperWord(word: "はい", start: 0.1, end: 0.5)])
        XCTAssertEqual(result.segments.count, 1)
        XCTAssertEqual(try JSONDecoder().decode(WhisperResult.self, from: Data(#"{"segments":[\#(segment)]}"#.utf8)).words, [])
    }

    /// What Groq really returned on 2026-12-18 for two synthetic voices taking turns, 0.7 s into a
    /// recording. The cues are when each voice spoke, with the delays of the Meet marker added.
    func testNamesEveryTurnOfARealReply() throws {
        let file = try XCTUnwrap(Bundle.module.url(forResource: "groq-word-times", withExtension: "json", subdirectory: "Fixtures"))
        let result = try JSONDecoder().decode(WhisperResult.self, from: Data(contentsOf: file))
        let turns: [(name: String, start: Double, end: Double)] = [
            ("B", 1, 5.413), ("C", 6.613, 11.547), ("B", 12.747, 17.702), ("C", 18.902, 24.783), ("B", 25.983, 26.773),
            ("C", 27.973, 30.738), ("B", 31.938, 36.805), ("C", 31.938, 36.545), ("C", 38.005, 40.797), ("B", 41.997, 47.738),
        ]
        let namer = SpeakerNamer(cues: turns.map {
            SpeakerCue(start: $0.start + 0.3, end: $0.end + 1, who: .person($0.name), source: .ax)
        })
        let lines = SegmentFilter.place(result, offset: 0.7, namer: namer)
        XCTAssertEqual(lines.map(\.name), ["B", "C", "B", "C", "B", "C", nil, "C", "B", "B"], "nobody is named while both speak")
        XCTAssertEqual(lines.map(\.text), result.segments.map(\.text))
    }

    func testAnUnnamedLineLeavesTheFieldOut() throws {
        let json = String(decoding: try JSONEncoder().encode(TranscriptSegment(speaker: .other, start: 0, end: 1, text: "x")), as: UTF8.self)
        XCTAssertFalse(json.contains("name"))
    }

    private func writeTone(_ name: String, seconds: Double, loud: Bool) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
        let file = try AVAudioFile(forWriting: folder.appendingPathComponent(name), settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
        ])
        let count = AVAudioFrameCount(seconds * 16_000)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count)!
        buffer.frameLength = count
        for i in 0..<Int(count) { buffer.floatChannelData![0][i] = loud ? 0.3 * sin(Float(i) * 0.2) : 0 }
        try file.write(from: buffer)
    }
}
