import HaasCoreML
import SpeakerCues
import XCTest
@testable import Kikitori
@testable import MeetingCore

/// Haas's pieces as the lines and words the rest of the app reads. No model is needed.
final class HaasLinesTests: XCTestCase {
    /// Pieces of 0.2 s each, one right after the other unless a pause is given before one.
    private func pieces(_ texts: [String], pauses: [Int: Double] = [:]) -> [TimedPiece] {
        var time = 0.0
        return texts.enumerated().map { index, text in
            time += pauses[index] ?? 0
            defer { time += 0.2 }
            return TimedPiece(text: text, start: time, end: time + 0.2)
        }
    }

    func testALineEndsAtTheEndOfASentenceAndAtAPause() {
        let result = HaasLines.text(pieces(["お願い", "します", "。", "次", "の", "件", "です", "が"], pauses: [6: 1.2]))
        XCTAssertEqual(result.lines.map(\.text), ["お願いします。", "次の件", "ですが"])
        XCTAssertEqual(result.lines.map(\.start), [0, 0.6, 2.4], accuracy: 0.001)
    }

    func testAShortPauseAndADecimalPointStayInTheLine() {
        let result = HaasLines.text(pieces(["約", "3", ".", "5", "倍", "、", "です"], pauses: [6: 0.6]))
        XCTAssertEqual(result.lines.map(\.text), ["約3.5倍、です"])
    }

    func testPunctuationStaysWithItsSentence() {
        let result = HaasLines.text(pieces(["本当", "？", "！", "はい"], pauses: [1: 1.5]))
        XCTAssertEqual(result.lines.map(\.text), ["本当？！", "はい"])
        XCTAssertEqual(result.words.map(\.text), ["本当？！", "はい"])
    }

    func testALongSentenceIsCutAtAComma() {
        let long = Array(repeating: "話", count: 110) + ["、"] + Array(repeating: "続", count: 10)
        XCTAssertEqual(HaasLines.text(pieces(long)).lines.map(\.text.count), [111, 10])
    }

    func testNoSpaceIsLeftInsideASentence() {
        let gaps = pieces(["印刷は", " 木曜日", "で", "、", " release", " notes", "も", "。"])
        XCTAssertEqual(HaasLines.text(gaps).lines.map(\.text), ["印刷は木曜日で、 release notesも。"])
        XCTAssertEqual(HaasLines.text(gaps, written: { $0 }).lines.map(\.text), ["印刷は 木曜日で、 release notesも。"])
        let terms = HaasTranscriber(engine: HaasEngine(directory: URL(fileURLWithPath: "/")), terms: [Term(written: "青木 一郎")!])
        XCTAssertEqual(terms.written("青木 一郎 さんは 木曜日です"), "青木 一郎さんは木曜日です")
    }

    func testNothingSaidIsNoLine() {
        XCTAssertEqual(HaasLines.text([]), ChunkText())
    }

    func testNamesAreGivenWhereTheSpeakerChangesWithinALine() {
        let result = HaasLines.text(pieces(["そう", "です", "か", "はい", "そう", "です", "。"]))
        let namer = SpeakerNamer(cues: [SpeakerCue(start: 0.4, end: 1.1, who: .person("A"), source: .ax),
                                        SpeakerCue(start: 1.1, end: 2.5, who: .person("B"), source: .ax)])
        let lines = SegmentFilter.place(result, offset: 0, namer: namer)
        XCTAssertEqual(lines.map(\.text), ["そうですか", "はいそうです。"])
        XCTAssertEqual(lines.map(\.name), ["A", "B"])
    }
}

final class ModelFailureTests: XCTestCase {
    /// A model that does not load.
    private struct Broken: Transcriber {
        let model = "broken"
        func prepare() async throws { throw TranscriptionError.modelFailed("sample") }
        func transcribe(_ chunk: AudioChunk) async throws -> ChunkText {
            XCTFail("nothing may be transcribed")
            return ChunkText()
        }
    }

    func testAModelThatDoesNotLoadStopsTheFinalPass() async {
        do {
            _ = try await FinalTranscription.run(folder: URL(fileURLWithPath: "/nonexistent"), meetingId: "x",
                                                 transcriber: Broken(), progress: { _ in })
            XCTFail("must not give an empty transcript, which would replace the live one")
        } catch {
            XCTAssertTrue("\(error)".contains("sample"), "\(error)")
        }
    }
}

private func XCTAssertEqual(_ a: [Double], _ b: [Double], accuracy: Double, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(a.count, b.count, file: file, line: line)
    for (x, y) in zip(a, b) { XCTAssertEqual(x, y, accuracy: accuracy, file: file, line: line) }
}
