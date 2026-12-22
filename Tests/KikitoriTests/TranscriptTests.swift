import SpeakerCues
import XCTest
@testable import Kikitori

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

final class ChunkingTests: XCTestCase {
    /// Tone bursts (speech stand-ins) separated by silence, at 16 kHz.
    private func signal(_ pattern: [(seconds: Double, loud: Bool)]) -> [Float] {
        var samples: [Float] = []
        for part in pattern {
            let count = Int(part.seconds * 16_000)
            samples += (0..<count).map { part.loud ? 0.3 * sin(Float($0) * 0.2) : Float.random(in: -0.0003...0.0003) }
        }
        return samples
    }

    private func seconds(_ frames: Range<Int>) -> (start: Double, duration: Double) {
        (Double(frames.lowerBound) / 16_000, Double(frames.count) / 16_000)
    }

    func testFinalSplitterLeavesOutLongSilenceAndKeepsTimes() {
        let audio = signal([(2, false), (5, true), (10, false), (4, true), (1, false)])
        let chunks = FinalSplitter.split(levels: SpeechActivity.frameLevels(audio[...])).map(seconds)
        XCTAssertEqual(chunks.count, 2)
        XCTAssertEqual(chunks[0].start, 2, accuracy: 0.4)
        XCTAssertEqual(chunks[1].start, 17, accuracy: 0.4)
        XCTAssertLessThan(chunks.map(\.duration).reduce(0, +), 11)
    }

    func testFinalSplitterRespectsTheSizeLimit() {
        let chunks = FinalSplitter.split(levels: SpeechActivity.frameLevels(signal([(25, true)])[...]), maxChunk: 10).map(seconds)
        XCTAssertTrue(chunks.allSatisfy { $0.duration <= 10.01 })
        XCTAssertEqual(chunks.map(\.duration).reduce(0, +), 25, accuracy: 0.1)
    }

    /// 20 ms levels: each part holds steady at `level` dBFS, give or take what real sound varies by.
    private func levels(_ pattern: [(seconds: Double, level: Float)]) -> [Float] {
        pattern.flatMap { part in (0..<Int(part.seconds * 50)).map { part.level + Float($0 % 7) - 3 } }
    }

    func testFinalSplitterKeepsAVeryQuietRecording() {
        let chunks = FinalSplitter.split(levels: levels([(5, -80), (8, -56), (10, -80), (6, -56), (5, -80)])).map(seconds)
        XCTAssertEqual(chunks.count, 2)
        XCTAssertEqual(chunks[0].start, 5, accuracy: 0.4)
        XCTAssertEqual(chunks[0].duration, 8.6, accuracy: 0.4)
        XCTAssertEqual(chunks[1].start, 23, accuracy: 0.4)
    }

    func testFinalSplitterFindsNoSpeechInSteadyNoise() {
        for level: Float in [-90, -75, -60, -52] {
            XCTAssertTrue(FinalSplitter.split(levels: levels([(60, level)])).isEmpty, "\(level) dBFS")
        }
    }

    func testTheOthersMaySpeakOnAfterTheMicrophoneEnds() {
        let others = [Bool](repeating: true, count: 60 * 50)
        let mic = levels([(5, -90), (5, -25)])
        XCTAssertEqual(FinalSplitter.split(levels: mic, others: others).count, 1)
        XCTAssertEqual(FinalSplitter.split(levels: [], others: others), [])
    }

    func testAQuietMicrophoneKeepsMyVoiceButNotTheEchoOfTheOthers() {
        // The others speak from 5 to 15 s and leave an echo as quiet as my answer at 20 s.
        let others = levels([(5, -90), (10, -25), (20, -90)]).map { $0 > -40 }
        let mic = levels([(5, -80), (10, -55), (5, -80), (6, -55), (9, -80)])
        let chunks = FinalSplitter.split(levels: mic, others: others).map(seconds)
        XCTAssertEqual(chunks.count, 1)
        XCTAssertEqual(chunks.first?.start ?? 0, 20, accuracy: 0.4)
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
