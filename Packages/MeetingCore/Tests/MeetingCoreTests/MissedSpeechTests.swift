import SpeakerCues
import XCTest
@testable import MeetingCore

final class MissedSpeechTests: XCTestCase {
    private struct Broken: Error {}

    /// Pieces that follow each other from `start`, each 0.4 s long.
    private func said(_ texts: [String], from start: Double) -> [TimedText] {
        texts.enumerated().map { TimedText(text: $1, start: start + Double($0) * 0.4, end: start + Double($0 + 1) * 0.4) }
    }

    /// Sound all the time but in `silent`.
    private func sound(_ seconds: Double = 8, silent: Range<Double>? = nil) -> [Bool] {
        (0..<Int(seconds * 50)).map { silent?.contains(Double($0) / 50) != true }
    }

    /// 「印刷は木曜日です。」 until 2 s, and 「次に受付の話をします」 from 6 s.
    private var written: [TimedText] {
        said(["印刷", "は", "木曜日", "です", "。"], from: 0) + said(["次に", "受付", "の", "話を", "します"], from: 6)
    }

    /// Hears `answers` one after another, and then nothing.
    private func fill(_ pieces: [TimedText], speech: [Bool]? = nil, answers: [[TimedText]]) async -> (text: String, pieces: [TimedText], asked: [Range<Double>]) {
        var asked: [Range<Double>] = []
        let result = await MissedSpeech.filled(pieces, speech: speech ?? sound(), frame: 0.02) { range in
            asked.append(range)
            return asked.count <= answers.count ? answers[asked.count - 1] : []
        }
        XCTAssertNil(result.error)
        return (result.pieces.map(\.text).joined(), result.pieces, asked)
    }

    func testASentenceThatWasLeftOutGoesWhereItWasSaid() async {
        let missed = said(["椅子", "が", "足り", "ません", "。"], from: 3)
        let result = await fill(written, answers: [missed, missed])
        XCTAssertEqual(result.text, "印刷は木曜日です。椅子が足りません。次に受付の話をします")
        XCTAssertEqual(result.pieces[5].start, 3)
        XCTAssertEqual(result.pieces[9].end, 5)
        XCTAssertEqual(result.asked, [1..<7, 1.5..<6.5], "a second short listening checks the first")
    }

    /// The second listening writes the neighbours again, and gives them times inside the gap.
    func testTheWordsBesideItAreNotWrittenTwice() async {
        let again = said(["曜日", "です", "。", "椅子", "が", "足り", "ません", "。", "次に", "受付"], from: 1.9)
        let filled = await fill(written, answers: [again, again])
        XCTAssertEqual(filled.text, "印刷は木曜日です。椅子が足りません。次に受付の話をします")
        let nothingNew = said(["曜日", "です", "。", "次に", "受付"], from: 1.9)
        let same = await fill(written, answers: [nothingNew, nothingNew])
        XCTAssertEqual(same.pieces, written)
    }

    func testAPieceThatIsHalfNewLosesTheOldHalf() async {
        let again = said(["です。椅子", "が", "足り", "ません", "次に"], from: 2.2)
        let result = await fill(written, answers: [again, again])
        XCTAssertEqual(result.text, "印刷は木曜日です。椅子が足りません次に受付の話をします")
    }

    func testTheEchoOfTheWordBesideItIsNotNew() async {
        let echo = said(["木", "曜日", "で"], from: 3)
        let result = await fill(written, answers: [echo, echo])
        XCTAssertEqual(result.pieces, written)
    }

    func testWhatTheModelWritesOnlyOnceIsANoise() async {
        let result = await fill(written, answers: [said(["かかり", "ます", "ので"], from: 3), said(["メートル"], from: 3)])
        XCTAssertEqual(result.pieces, written)
    }

    func testLaughterFillersAndShortRepliesAreNotAdded() async {
        for noise in [["フフ", "フフ", "フッ"], ["ハハハ", "ハハ"], ["うん", "うん"], ["えーと", "、", "あのー", "、"], ["まあ", "、", "その", "、", "はい"], ["aと", "えいと", "。"], ["えーと", "ですね", "。"], ["。"], []] {
            let heard = said(noise, from: 3)
            let result = await fill(written, answers: [heard, heard])
            XCTAssertEqual(result.pieces, written, "\(noise)")
        }
    }

    func testTextTooLongForItsTimeWasSaidBesideTheGap() async {
        let heard = [TimedText(text: "椅子が足りません", start: 5.8, end: 6.4)]
        let result = await fill(written, answers: [heard, heard])
        XCTAssertEqual(result.pieces, written)
    }

    func testOnlyPlacesWithSoundAndWithoutTextAreHeardAgain() async {
        let silent = await fill(written, speech: sound(silent: 2..<5.5), answers: [])
        XCTAssertEqual(silent.asked, [])
        let quick = await fill(said(["印刷", "は"], from: 0) + said(["木曜日", "です"], from: 1.5), speech: sound(2.5), answers: [])
        XCTAssertEqual(quick.asked, [], "0.7 s")
        let long = await fill(said(["印刷"], from: 0) + said(["次に"], from: 9.4), speech: sound(9.8), answers: [])
        XCTAssertEqual(long.asked, [], "9 s of the noise of a room")
    }

    func testNothingOutsideTheChunkIsHeard() async {
        let nothing = await fill([], speech: sound(4), answers: [])
        XCTAssertEqual(nothing.asked, [0..<4])
        let edges = await fill(said(["受付"], from: 3), speech: sound(6), answers: [])
        XCTAssertEqual(edges.asked, [0..<4, 2.4..<6])
    }

    func testAFailureKeepsWhatIsThere() async {
        let pieces = written + said(["終わり"], from: 11)
        var asked = 0
        let missed = said(["椅子", "が", "足り", "ません"], from: 3)
        let result = await MissedSpeech.filled(pieces, speech: sound(11.4), frame: 0.02) { _ in
            asked += 1
            if asked > 2 { throw Broken() }
            return missed
        }
        XCTAssertTrue(result.error is Broken)
        XCTAssertEqual(result.pieces, Array(written[..<5]) + missed + Array(pieces[5...]))
        let atOnce = await MissedSpeech.filled(pieces, speech: sound(11.4), frame: 0.02) { _ in throw Broken() }
        XCTAssertEqual(atOnce.pieces, pieces)
    }
}
