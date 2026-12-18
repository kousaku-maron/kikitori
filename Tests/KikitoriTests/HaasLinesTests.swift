import HaasCoreML
import SpeakerCues
import XCTest
@testable import Kikitori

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
        let result = HaasLines.result(pieces(["お願い", "します", "。", "次", "の", "件", "です", "が"], pauses: [6: 1.2]), wordTimes: false)
        XCTAssertEqual(result.segments.map(\.text), ["お願いします。", "次の件", "ですが"])
        XCTAssertEqual(result.segments.map(\.start), [0, 0.6, 2.4], accuracy: 0.001)
        XCTAssertEqual(result.words, [])
    }

    func testAShortPauseAndADecimalPointStayInTheLine() {
        let result = HaasLines.result(pieces(["約", "3", ".", "5", "倍", "、", "です"], pauses: [6: 0.6]), wordTimes: false)
        XCTAssertEqual(result.segments.map(\.text), ["約3.5倍、です"])
    }

    func testPunctuationStaysWithItsSentence() {
        let result = HaasLines.result(pieces(["本当", "？", "！", "はい"], pauses: [1: 1.5]), wordTimes: true)
        XCTAssertEqual(result.segments.map(\.text), ["本当？！", "はい"])
        XCTAssertEqual(result.words.map(\.word), ["本当？！", "はい"])
    }

    func testALongSentenceIsCutAtAComma() {
        let long = Array(repeating: "話", count: 110) + ["、"] + Array(repeating: "続", count: 10)
        XCTAssertEqual(HaasLines.result(pieces(long), wordTimes: false).segments.map(\.text.count), [111, 10])
    }

    func testNothingSaidIsNoLine() {
        XCTAssertEqual(HaasLines.result([], wordTimes: true), WhisperResult(segments: []))
    }

    func testNamesAreGivenWhereTheSpeakerChangesWithinALine() {
        let result = HaasLines.result(pieces(["そう", "です", "か", "はい", "そう", "です", "。"]), wordTimes: true)
        let namer = SpeakerNamer(cues: [SpeakerCue(start: 0.4, end: 1.1, who: .person("A"), source: .ax),
                                        SpeakerCue(start: 1.1, end: 2.5, who: .person("B"), source: .ax)])
        let lines = SegmentFilter.place(result, offset: 0, namer: namer)
        XCTAssertEqual(lines.map(\.text), ["そうですか", "はいそうです。"])
        XCTAssertEqual(lines.map(\.name), ["A", "B"])
    }
}

final class LocalFailureTests: XCTestCase {
    /// A model that does not load.
    private struct Broken: Transcriber {
        let model = "broken"
        func prepare() async throws { throw TranscriptionError.localModelFailed("sample") }
        func transcribe(_ chunk: AudioChunk, wordTimes: Bool) async throws -> WhisperResult {
            XCTFail("nothing may be transcribed")
            return WhisperResult(segments: [])
        }
    }

    func testAModelThatDoesNotLoadStopsTheFinalPassAndSaysThatNothingWasSent() async {
        do {
            _ = try await FinalTranscription.run(folder: URL(fileURLWithPath: "/nonexistent"), meetingId: "x",
                                                 transcriber: Broken(), progress: { _ in })
            XCTFail("must not give an empty transcript, which would replace the live one")
        } catch {
            XCTAssertTrue("\(error)".contains("Groq には送っていません"), "\(error)")
        }
    }
}

private func XCTAssertEqual(_ a: [Double], _ b: [Double], accuracy: Double, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(a.count, b.count, file: file, line: line)
    for (x, y) in zip(a, b) { XCTAssertEqual(x, y, accuracy: accuracy, file: file, line: line) }
}
