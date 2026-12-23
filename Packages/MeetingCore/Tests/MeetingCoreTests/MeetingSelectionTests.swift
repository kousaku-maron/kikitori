import XCTest
@testable import MeetingCore

final class MeetingSelectionTests: XCTestCase {
    private let order = ["m1", "m2", "m3", "m4", "m5"]

    func testAPlainClickSelectsOnlyThatMeetingAndOpensIt() {
        var selection = MeetingSelection(meetings: ["m1", "m2"])
        selection.click("m3", .replace, order: order)
        XCTAssertEqual(selection.meetings, ["m3"])
        XCTAssertEqual(selection.single, "m3")
    }

    func testCommandClickAddsAndRemoves() {
        var selection = MeetingSelection()
        selection.click("m1", .replace, order: order)
        selection.click("m3", .toggle, order: order)
        XCTAssertEqual(selection.meetings, ["m1", "m3"])
        XCTAssertNil(selection.single, "two meetings open no detail")
        selection.click("m1", .toggle, order: order)
        XCTAssertEqual(selection.meetings, ["m3"])
    }

    func testShiftClickSelectsTheRunFromTheLastClickInEitherDirection() {
        var selection = MeetingSelection()
        selection.click("m2", .replace, order: order)
        selection.click("m4", .extend, order: order)
        XCTAssertEqual(selection.meetings, ["m2", "m3", "m4"])
        selection.click("m1", .extend, order: order)
        XCTAssertEqual(selection.meetings, ["m1", "m2"], "the range restarts from the same anchor")
    }

    func testShiftClickWithNothingSelectedActsLikeAPlainClick() {
        var selection = MeetingSelection()
        selection.click("m3", .extend, order: order)
        XCTAssertEqual(selection.meetings, ["m3"])
    }

    func testChoosingAScopeClearsTheMeetings() {
        var selection = MeetingSelection(meetings: ["m1"])
        selection.choose(.unfiled)
        XCTAssertEqual(selection.scope, .unfiled)
        XCTAssertTrue(selection.meetings.isEmpty)
    }

    func testOpeningAMeetingOutsideTheScopeSwitchesToAllMeetings() {
        var selection = MeetingSelection(scope: .folder("f1"))
        selection.open("new", visible: ["m1"])
        XCTAssertEqual(selection.scope, .all)
        XCTAssertEqual(selection.single, "new")

        selection.choose(.folder("f1"))
        selection.open("m1", visible: ["m1"])
        XCTAssertEqual(selection.scope, .folder("f1"))
    }

    func testGoingBackFromAMeetingFindsTheListAsItWas() {
        var selection = MeetingSelection(scope: .folder("f1"))
        selection.open("m3", visible: order)
        XCTAssertEqual(selection.opened, "m3")
        selection.close()
        XCTAssertNil(selection.opened)
        XCTAssertEqual(selection.scope, .folder("f1"))
        XCTAssertEqual(selection.meetings, ["m3"])
        selection.step(1, order: order)
        XCTAssertEqual(selection.single, "m4")
    }

    func testDeletedMeetingsLeaveTheSelectionAndAnOpenOneGoesBackToTheList() {
        var selection = MeetingSelection(scope: .folder("f1"))
        selection.open("m3", visible: order)
        selection.keep(["m1", "m2"])
        XCTAssertNil(selection.opened)
        XCTAssertTrue(selection.meetings.isEmpty)
        XCTAssertEqual(selection.scope, .folder("f1"))

        selection.click("m1", .replace, order: order)
        selection.click("m2", .toggle, order: order)
        selection.keep(["m1"])
        XCTAssertEqual(selection.meetings, ["m1"])
        selection.step(1, order: ["m1"])
        XCTAssertEqual(selection.single, "m1", "the arrow keys still work")
    }

    func testArrowKeysStepThroughTheListAndStopAtTheEnds() {
        var selection = MeetingSelection()
        selection.step(1, order: order)
        XCTAssertEqual(selection.single, "m1")
        selection.step(1, order: order)
        XCTAssertEqual(selection.single, "m2")
        selection.step(-5, order: order)
        XCTAssertEqual(selection.single, "m1")
    }

    func testShiftArrowsGrowAndShrinkTheRunAndAPlainArrowGoesOnFromItsEnd() {
        var selection = MeetingSelection(meetings: ["m2"])
        selection.step(1, order: order, extending: true)
        selection.step(1, order: order, extending: true)
        XCTAssertEqual(selection.meetings, ["m2", "m3", "m4"])
        selection.step(-1, order: order, extending: true)
        XCTAssertEqual(selection.meetings, ["m2", "m3"])
        selection.step(1, order: order)
        XCTAssertEqual(selection.meetings, ["m4"])
    }

    func testArrowKeysStepThroughTheFolders() {
        let scopes: [MeetingScope] = [.all, .unfiled, .folder("f1")]
        var selection = MeetingSelection(meetings: ["m1"])
        selection.stepScope(1, order: scopes)
        XCTAssertEqual(selection.scope, .unfiled)
        XCTAssertTrue(selection.meetings.isEmpty)
        selection.stepScope(5, order: scopes)
        XCTAssertEqual(selection.scope, .folder("f1"))
        selection.stepScope(-5, order: scopes)
        XCTAssertEqual(selection.scope, .all)
    }

    func testActionsOnASelectedMeetingApplyToTheWholeSelection() {
        var selection = MeetingSelection()
        selection.click("m1", .replace, order: order)
        selection.click("m2", .toggle, order: order)
        XCTAssertEqual(selection.targets(for: "m2"), ["m1", "m2"])
        XCTAssertEqual(selection.targets(for: "m5"), ["m5"], "right-clicking outside the selection acts on that row only")
    }

    func testDraggedMeetingsSurviveTheTripAndUnknownTextIsIgnored() {
        let payload = MeetingDrag.payload(["m1", "m2"])
        XCTAssertEqual(MeetingDrag.ids(in: [payload], known: ["m1", "m2"]), ["m1", "m2"])
        XCTAssertEqual(MeetingDrag.ids(in: ["hello\nm2", "m2"], known: ["m1", "m2"]), ["m2"])
    }
}
