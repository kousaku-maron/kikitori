import SpeakerCues
import XCTest
@testable import MeetingCore

final class EchoDeduperTests: XCTestCase {
    private func segment(_ speaker: Speaker, _ start: Double, _ end: Double, _ text: String) -> TranscriptSegment {
        TranscriptSegment(speaker: speaker, start: start, end: end, text: text)
    }

    func testHidesMyLineThatRepeatsTheOtherSideAtTheSameTime() {
        let result = EchoDeduper.apply([
            segment(.other, 10, 14, "リリースは来週の水曜日に行う見込みです。"),
            segment(.me, 10.3, 14.2, "リリースは来週水曜日に行う見込みです"),
        ])
        XCTAssertEqual(result[1].dropped, .echo)
        XCTAssertNil(result[0].dropped)
    }

    func testKeepsMyOwnReplyThatOverlapsInTime() {
        let result = EchoDeduper.apply([
            segment(.other, 10, 14, "リリースは来週の水曜日に行う見込みです。"),
            segment(.me, 12, 15, "はい、日程は問題ありません。"),
        ])
        XCTAssertNil(result[1].dropped)
    }

    func testKeepsTheSameWordsSaidAtAnotherTime() {
        let result = EchoDeduper.apply([
            segment(.other, 10, 14, "ありがとうございます、よろしくお願いします。"),
            segment(.me, 40, 43, "ありがとうございます、よろしくお願いします。"),
        ])
        XCTAssertNil(result[1].dropped)
    }

    func testMatchesAnEchoSpanningTwoOtherLines() {
        let result = EchoDeduper.apply([
            segment(.other, 10, 12, "予算の配分と、"),
            segment(.other, 12, 15, "採用の進め方について。"),
            segment(.me, 10.5, 15, "予算の配分と採用の進め方について"),
        ])
        XCTAssertEqual(result[2].dropped, .echo)
    }
}

final class SegmentFilterTests: XCTestCase {
    private func line(_ text: String) -> TimedText { TimedText(text: text, start: 1, end: 3) }

    func testPlacesSegmentsOnTheMeetingTimeline() {
        let placed = SegmentFilter.place([line(" こんにちは ")], speaker: .me, offset: 30)
        XCTAssertEqual(placed, [TranscriptSegment(speaker: .me, start: 31, end: 33, text: "こんにちは")])
    }

    func testDropsALineOfPunctuation() {
        XCTAssertEqual(SegmentFilter.place([line("…。")], speaker: .me, offset: 0)[0].dropped, .noSpeech)
    }

    /// Transcripts of versions up to 0.7, which wrote with other models, stay readable.
    func testEveryReasonOfAnOlderTranscriptIsRead() throws {
        for reason in ["no_speech", "hallucination", "filler", "echo"] {
            let json = #"{"speaker":"me","start":0,"end":1,"text":"はい","dropped":"\#(reason)"}"#
            XCTAssertEqual(try JSONDecoder().decode(TranscriptSegment.self, from: Data(json.utf8)).dropped?.rawValue, reason)
        }
    }

    func testDropsSingleCharacterAndFillerOnlyLines() {
        for text in ["ん", "ん。", "あ", "えー", "えーっと、", "うーん…"] {
            XCTAssertEqual(SegmentFilter.place([line(text)], speaker: .me, offset: 0)[0].dropped, .filler, text)
        }
    }

    func testKeepsShortRepliesAndLinesThatStartWithAFiller() {
        for text in ["はい", "うん", "いいえ", "えー、来週にしましょう"] {
            XCTAssertNil(SegmentFilter.place([line(text)], speaker: .me, offset: 0)[0].dropped, text)
        }
    }

    func testKeepsAConfidentThankYou() {
        XCTAssertNil(SegmentFilter.place([line("ありがとうございました。")], speaker: .other, offset: 0)[0].dropped)
    }
}

final class MeetingStoreTests: XCTestCase {
    func testTranscriptRoundTripsWithMissingRanges() throws {
        let transcript = Transcript(meetingId: "x", pass: .final, model: "m", language: "ja",
                                    segments: [TranscriptSegment(speaker: .me, start: 1, end: 2, text: "はい", dropped: .echo)],
                                    missing: [TranscriptGap(speaker: .other, start: 10, end: 40)])
        let data = try JSONEncoder().encode(transcript)
        XCTAssertEqual(try JSONDecoder().decode(Transcript.self, from: data), transcript)
        XCTAssertTrue(transcript.visibleSegments.isEmpty)
    }

    func testReadsATranscriptWithoutMissing() throws {
        let json = #"{"version":1,"meetingId":"x","pass":"live","model":"m","language":"ja","segments":[]}"#
        XCTAssertEqual(try JSONDecoder().decode(Transcript.self, from: Data(json.utf8)).missing, [])
    }
}
