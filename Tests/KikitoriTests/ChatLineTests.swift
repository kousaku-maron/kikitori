import XCTest
@testable import Kikitori

final class ChatLineTests: XCTestCase {
    private func segment(_ speaker: Speaker, _ start: Double) -> TranscriptSegment {
        TranscriptSegment(speaker: speaker, start: start, end: start + 2, text: "x")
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
}
