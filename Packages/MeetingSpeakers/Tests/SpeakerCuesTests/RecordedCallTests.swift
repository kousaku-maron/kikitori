import MeetModel
import XCTest
@testable import SpeakerCues

final class RecordedCallTests: XCTestCase {
    private var call = RecordedCall()

    private func page(_ code: String, _ title: String? = nil, _ people: [String] = [], inCall: Bool = true) -> Reading {
        Reading(place: .page, participants: people, speaking: [], inCall: inCall, people: people, title: title, call: code)
    }
    private func small(_ people: [String]) -> Reading {
        Reading(place: .miniWindow, participants: people, speaking: [], inCall: true, people: people)
    }
    private func look(_ readings: Reading..., times: Int = 10) { for _ in 0..<times { call.look(readings) } }

    func testTheCallOfTheRecordingGivesItsTitleAndPeople() {
        look(page("a", inCall: false))
        XCTAssertNil(call.title)
        look(page("a", "定例", ["Alice", "Bob"]))
        XCTAssertEqual(call.title, "定例")
        XCTAssertEqual(call.people, ["Alice", "Bob"])
    }

    func testSomeoneWhoLeavesStaysAndSomeoneSeenForAnInstantIsLeftOut() {
        look(page("a", nil, ["Alice", "Bob"]))
        look(page("a", nil, ["Alice", "Carol"]), times: 2)
        look(page("a", nil, ["Alice"]))
        XCTAssertEqual(call.people, ["Alice", "Bob"])
        look(page("a", nil, ["Alice", "Dana"]))
        XCTAssertEqual(call.people, ["Alice", "Bob", "Dana"])
    }

    func testATitleMustStayAndTheFirstOneWins() {
        look(page("a"))
        look(page("a", "読みかけ"), times: 2)
        XCTAssertNil(call.title)
        look(page("a", "定例"))
        look(page("a", "名前を変えた定例"))
        XCTAssertEqual(call.title, "定例")
    }

    func testTheNextCallDoesNotMixIn() {
        look(page("a", nil, ["Alice"]))
        look(page("a", inCall: false))
        look(page("b", "次の会議", ["Zoe"]))
        look(small(["Zoe"]))
        XCTAssertNil(call.title)
        XCTAssertEqual(call.people, ["Alice"])
        look(page("a", "定例", ["Alice", "Bob"]))
        XCTAssertEqual(call.title, "定例", "the user came back")
        XCTAssertEqual(call.people, ["Alice", "Bob"])
    }

    func testTheNextCallDoesNotMixInWithoutAPageInBetween() {
        look(page("a", nil, ["Alice"]))
        look()
        look(page("b", "次の会議", ["Zoe"]))
        XCTAssertNil(call.title)
        XCTAssertEqual(call.people, ["Alice"])
    }

    func testAnotherMeetTabThatIsOnlyOpenChangesNothing() {
        look(page("a", "定例", ["Alice"]))
        look(page("b", inCall: false))
        look(page("b", inCall: false), small(["Alice", "Bob"]))
        XCTAssertEqual(call.title, "定例")
        XCTAssertEqual(call.people, ["Alice", "Bob"], "the call goes on in the small window")
        look(page("b", inCall: false))
        look(page("a", "定例", ["Alice", "Carol"]))
        XCTAssertEqual(call.people, ["Alice", "Bob", "Carol"])
    }

    func testTwoCallsAtOnceSayNothing() {
        look(page("a", "定例", ["Alice"]), page("b", "別の会議", ["Zoe"]))
        XCTAssertNil(call.title)
        XCTAssertEqual(call.people, [])
    }

    func testASmallWindowGetsItsTitleWhenThePageComesBack() {
        look(small(["Alice", "Bob"]))
        XCTAssertEqual(call.people, ["Alice", "Bob"])
        XCTAssertNil(call.title)
        look()
        look(page("a", "定例", ["Alice", "Bob", "Carol"]))
        XCTAssertEqual(call.title, "定例")
        XCTAssertEqual(call.people, ["Alice", "Bob", "Carol"])
    }

    func testAfterACallThatWasOnlyInTheSmallWindowThePageIsAnother() {
        look(small(["Alice"]))
        look(page("b", inCall: false))
        look(small(["Zoe"]))
        look(page("b", "次の会議", ["Zoe"]))
        XCTAssertNil(call.title)
        XCTAssertEqual(call.people, ["Alice"])
    }

    func testTheSmallWindowOfThisCallBesideThePageOfAnother() {
        look(page("a", "定例", ["Alice"]))
        look(page("b", "別の会議", ["Zoe"]), small(["Alice", "Bob"]))
        XCTAssertEqual(call.people, ["Alice"])
    }
}
