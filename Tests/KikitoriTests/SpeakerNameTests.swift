import AVFoundation
import MeetModel
import SpeakerCues
import XCTest
@testable import Kikitori
@testable import MeetingCore

/// Returns one fixed text for the other side, and nothing for me.
private struct FixedTranscriber: Transcriber {
    let model = "fixed"
    let text: ChunkText
    func transcribe(_ chunk: AudioChunk) async throws -> ChunkText { chunk.speaker == .other ? text : ChunkText() }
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
        let capture = SpeakerCapture(folder: folder, started: .now, knownSelf: nil)
        for (i, reading) in readings.enumerated() { capture.look(reading, at: Double(i) * 0.2) }
        XCTAssertEqual(SpeakerLog.decode(Data(try speakersFile().utf8)).count, 2, "written before the recording stops")
        XCTAssertEqual(capture.stop(duration: 12), "Chiba")
        XCTAssertEqual(try speakersFile(), """
        {"end":4,"name":"Aoki","source":"ax","start":0.2}
        {"end":9.8,"name":"Baba","source":"ax","start":4}

        """)

        try writeTone(MeetingStore.micEchoCancelledFileName, seconds: 12, loud: false)
        try writeTone(MeetingStore.systemFileName, seconds: 12, loud: true)
        try MeetingStore.write(record, to: folder)
        let transcriber = FixedTranscriber(text: ChunkText(
            lines: [.init(text: "終わりました。 次は何ですか？", start: 1, end: 5), .init(text: "聞こえますか", start: 10.5, end: 11.5)],
            words: [.init(text: "終わり", start: 1, end: 2), .init(text: "ました", start: 2, end: 3),
                    .init(text: "次は", start: 3.6, end: 4), .init(text: "何ですか", start: 4, end: 5),
                    .init(text: "聞こえますか", start: 10.5, end: 11.5)]))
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
        let capture = SpeakerCapture(folder: folder, started: .now, knownSelf: nil)
        for (i, reading) in readings.enumerated() { capture.look(reading, at: Double(i) * 0.2) }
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
        let lines = [(1.0, 3.0, "始めます"), (6.0, 8.0, "次の話です"), (9.0, 11.0, "質問です")].map { TimedText(text: $0.2, start: $0.0, end: $0.1) }
        let transcriber = FixedTranscriber(text: ChunkText(lines: lines, words: lines))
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
        let line = TimedText(text: "始めます", start: 1, end: 3)
        let transcript = try await FinalTranscription.run(
            folder: folder, meetingId: "x", transcriber: FixedTranscriber(text: ChunkText(lines: [line], words: [line])),
            separateVoices: { _, _ in throw CocoaError(.fileReadCorruptFile) }, progress: { _ in })
        XCTAssertEqual(transcript.visibleSegments.map(\.name), ["Aoki"])
    }

    /// Aoki's mark was on for the first part, and nobody's for the rest. The sound says who goes on.
    @MainActor
    func testTheSoundOfALineChecksItsName() async throws {
        let cues = stride(from: 0.5, to: 9, by: 3).map { SpeakerCue(start: $0, end: $0 + 2.5, who: .person("Aoki"), source: .ax) }
        try MeetingStore.writeSpeakerCues(cues, to: folder)
        try writeTone(MeetingStore.micEchoCancelledFileName, seconds: 16, loud: false)
        try writeTone(MeetingStore.systemFileName, seconds: 16, loud: true)
        let lines = [(1.0, 3.0, "始めます"), (11.0, 12.0, "次の話です"), (14.0, 15.0, "質問です")].map { TimedText(text: $0.2, start: $0.0, end: $0.1) }
        func names(_ voiceprints: @escaping FinalTranscription.VoiceprintMaker) async throws -> [String?] {
            try await FinalTranscription.run(
                folder: folder, meetingId: "x", transcriber: FixedTranscriber(text: ChunkText(lines: lines, words: lines)),
                separateVoices: nil, voiceprints: voiceprints, progress: { _ in }).visibleSegments.map(\.name)
        }
        let checked = try await names { _ in { start, _ in start < 13 ? [1, 0] : [0, 1] } }
        XCTAssertEqual(checked, ["Aoki", "Aoki", nil])
        let withoutModels = try await names { _ in throw CocoaError(.fileReadCorruptFile) }
        XCTAssertEqual(withoutModels, ["Aoki", nil, nil], "the marks still name what they can")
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
        let capture = SpeakerCapture(folder: folder, started: .now, knownSelf: nil)
        func look(_ i: Int) { capture.look(page(i < 20 ? ["Aoki"] : ["Baba"], i), at: Double(i) * 0.2) }
        for i in 0..<25 { look(i) }
        XCTAssertEqual(capture.soFar.filter { $0.source == .ax }.map(\.name), ["Aoki", "Baba"])
        func bubbles(_ end: Double) -> Int {
            ChatLine.lines([TranscriptSegment(speaker: .other, start: 0, end: 3.4, text: "終わりました。"),
                            TranscriptSegment(speaker: .other, start: 3.6, end: end, text: "次は")], cues: capture.soFar).count
        }
        XCTAssertEqual(bubbles(4.8), 2)
        for i in 25..<40 { look(i) }
        XCTAssertEqual(bubbles(7.8), 2)
        capture.stop(duration: 8)
    }

    func testNothingIsWrittenWhenNobodyWasSeen() {
        let capture = SpeakerCapture(folder: folder, started: .now, knownSelf: nil)
        for i in 0..<10 { capture.look(nil, at: Double(i) * 0.2) }
        XCTAssertNil(capture.stop(duration: 2))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent(MeetingStore.speakersFileName).path))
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
