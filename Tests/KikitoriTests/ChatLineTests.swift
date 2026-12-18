import XCTest
@testable import Kikitori

final class ChatLineTests: XCTestCase {
    private func segment(_ speaker: Speaker, _ start: Double, name: String? = nil) -> TranscriptSegment {
        TranscriptSegment(speaker: speaker, start: start, end: start + 2, text: "x", name: name)
    }

    func testEachPersonStartsARunWithTheirName() {
        let lines = ChatLine.lines([
            segment(.other, 0, name: "Aoki"), segment(.other, 3, name: "Aoki"), segment(.other, 6, name: "Baba"),
            segment(.other, 9), segment(.me, 12),
        ])
        XCTAssertEqual(lines.map(\.startsRun), [true, false, true, true, true])
        XCTAssertEqual(lines.map(\.showsName), [true, false, true, true, false], "an unnamed line among names says 相手")
        XCTAssertEqual(lines[0].spokenLabel, "Aoki、00:00、x")
    }

    func testOnlyTheFirstLineOfARunShowsItsTime() {
        let lines = ChatLine.lines([segment(.other, 0), segment(.other, 3), segment(.me, 6), segment(.me, 9), segment(.other, 12)])
        XCTAssertEqual(lines.map(\.startsRun), [true, false, true, false, true])
    }

    func testLinesFollowTheRecordingOrderWhateverTheInputOrder() {
        let lines = ChatLine.lines([segment(.me, 9), segment(.other, 0), segment(.me, 4)])
        XCTAssertEqual(lines.map(\.segment.start), [0, 4, 9])
        XCTAssertEqual(lines.map(\.startsRun), [true, true, false])
    }

    func testMyLinesGoOnTheRightAndNamesStayHiddenWithOneOtherSpeaker() {
        let lines = ChatLine.lines([segment(.other, 0), segment(.me, 3)])
        XCTAssertEqual(lines.map(\.isMine), [false, true])
        XCTAssertEqual(lines.map(\.showsName), [false, false])
    }

    func testClockDropsTheHourUntilThereIsOne() {
        XCTAssertEqual(clock(12), "00:12")
        XCTAssertEqual(clock(756), "12:36")
        XCTAssertEqual(clock(3723), "1:02:03")
    }

    func testVoiceOverReadsWhoWhenAndWhat() {
        let segments = [TranscriptSegment(speaker: .me, start: 19.5, end: 20, text: "お願いします。"),
                        TranscriptSegment(speaker: .other, start: 3723, end: 3724, text: "はい。")]
        XCTAssertEqual(ChatLine.lines(segments).map(\.spokenLabel), ["自分、00:19、お願いします。", "相手、1:02:03、はい。"])
    }

    func testKeysMoveThroughTheLinesAndStopAtTheEnds() {
        let lines = ChatLine.lines((0..<30).map { TranscriptSegment(speaker: .me, start: Double($0), end: Double($0), text: "") })
        XCTAssertEqual(ChatLine.move(.downArrow, from: nil, in: lines), lines[0].id)
        XCTAssertEqual(ChatLine.move(.pageDown, from: lines[0].id, in: lines), lines[10].id)
        XCTAssertEqual(ChatLine.move(.end, from: lines[10].id, in: lines), lines[29].id)
        XCTAssertEqual(ChatLine.move(.downArrow, from: lines[29].id, in: lines), lines[29].id)
        XCTAssertEqual(ChatLine.move(.home, from: lines[29].id, in: lines), lines[0].id)
        XCTAssertNil(ChatLine.move(.downArrow, from: nil, in: []))
    }
}
