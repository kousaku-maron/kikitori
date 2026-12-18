import MeetModel
import XCTest
@testable import SpeakerCues

final class CueTrackerTests: XCTestCase {
    private var level = 0

    /// A call page. Markers change on every reading, as they do while someone speaks.
    private func page(_ people: [String], lit: [String] = [], bars: [String] = [], me: String? = nil, unreadable: [String] = [],
                      muted: [String] = [], micMuted: Bool? = nil, more: Bool = false, sameMarkers: Bool = false, in place: Place = .page) -> Reading {
        if !sameMarkers { level += 1 }
        return Reading(place: place, participants: people, speaking: lit + bars, bySignal: [.screen: bars], me: me, inCall: true, tiles: people.map { Tile(name: $0, bounds: nil) },
                       unreadable: unreadable, muted: muted, micMuted: micMuted, hasMorePeople: more, markers: [["\(level)"]])
    }

    /// Feeds one reading every 0.2 s and returns the settled cues.
    private func run(_ tracker: inout CueTracker, _ readings: [Reading?]) -> [SpeakerCue] {
        var cues: [SpeakerCue] = []
        for (i, reading) in readings.enumerated() { cues += tracker.look(reading, at: Double(i) * 0.2) }
        cues += tracker.finish()
        return tracker.settle(cues, duration: Double(readings.count) * 0.2)
    }

    private func cues(_ readings: [Reading?], knownSelf: String? = nil) -> [SpeakerCue] {
        var tracker = CueTracker(knownSelf: knownSelf)
        return run(&tracker, readings)
    }

    private func times(_ cues: [SpeakerCue]) -> [String] {
        cues.map { String(format: "%@ %.1f-%.1f %@", $0.name ?? "?", $0.start, $0.end, $0.source.rawValue) }
    }

    private let trio = ["Aoki", "Baba", "Chiba"]

    func testALitTileBecomesOneCue() {
        let readings = (0..<20).map { page(trio, lit: (5..<10).contains($0) ? ["Aoki"] : []) }
        XCTAssertEqual(times(cues(readings)), ["Aoki 1.0-2.0 ax"])
    }

    func testAHiddenPageEndsTheCueAtTheLastLookAndStaysUnknown() {
        // The page is hidden from 2.0 s. Its tree would still say Aoki; the caller passes nil.
        let readings: [Reading?] = (0..<10).map { _ in page(trio, lit: ["Aoki"]) } + Array(repeating: nil, count: 20)
        XCTAssertEqual(times(cues(readings)), ["Aoki 0.2-1.8 ax"])
    }

    func testTheFirstReadingAfterBeingHiddenIsNotBelieved() {
        let readings: [Reading?] = [page(trio), nil, nil, page(trio, lit: ["Aoki"]), page(trio), page(trio)]
        XCTAssertEqual(times(cues(readings)), [])
    }

    func testTheCallMovingToTheSmallWindowGoesOnWithANewCue() {
        // The page is hidden at 1.0 s, and the small window is there at the next look. The first
        // reading of each place is not believed.
        let readings = (0..<5).map { _ in page(trio, lit: ["Aoki"]) }
            + (0..<5).map { _ in page(trio, lit: ["Baba"], in: .miniWindow) }
            + (0..<5).map { _ in page(trio, lit: ["Aoki"]) }
        XCTAssertEqual(times(cues(readings)), ["Aoki 0.2-0.8 ax", "Baba 1.2-1.8 ax", "Aoki 2.2-2.8 ax"])
    }

    func testAMarkerThatStopsChangingIsAFrozenPage() {
        // Nobody noticed that the page was covered at 1.0 s: the same lit tree comes back for 10 s.
        let readings = (0..<5).map { _ in page(trio, lit: ["Aoki"]) }
            + (0..<50).map { _ in page(trio, lit: ["Aoki"], sameMarkers: true) }
        XCTAssertEqual(times(cues(readings)), ["Aoki 0.2-0.8 ax"])
    }

    func testAStallInTheReadingsLeavesAHole() {
        var tracker = CueTracker()
        var found: [SpeakerCue] = []
        for time in [0, 0.2, 0.4, 0.6, 9, 9.2, 9.4] { found += tracker.look(page(trio, lit: ["Aoki"]), at: time) }
        found += tracker.finish()
        XCTAssertEqual(times(found), ["Aoki 0.2-0.6 ax", "Aoki 9.0-9.4 ax"])
    }

    func testSomeoneWithTheCameraOnMakesTheOthersUnsure() {
        XCTAssertEqual(times(cues((0..<10).map { _ in page(trio, lit: ["Aoki"], unreadable: ["Baba"]) })), [])
    }

    func testTheUsersOwnCameraDoesNotMatter() {
        let readings = (0..<10).map { _ in page(trio, lit: ["Aoki"], me: "Chiba", unreadable: ["Chiba"]) }
        XCTAssertEqual(times(cues(readings)), ["Aoki 0.2-1.8 ax"])
    }

    func testTheUserIsNeverOnTheOtherTrack() {
        let readings = (0..<10).map { page(trio, lit: ["Chiba"], me: $0 == 8 ? "Chiba" : nil) }
        XCTAssertEqual(times(cues(readings)), [])
    }

    func testOutsideACallNothingIsRead() {
        var lobby = page(trio, lit: ["Aoki"])
        lobby.inCall = false
        XCTAssertEqual(times(cues(Array(repeating: lobby, count: 10))), [])
    }

    // MARK: The screen

    func testBarsInAMicrophoneIconAreACueFromTheScreen() {
        // Dots between two words, and silence after 2.0 s.
        let readings = (0..<20).map { page(trio, bars: (5..<10).contains($0) && $0 != 7 ? ["Baba"] : []) }
        XCTAssertEqual(times(cues(readings)), ["Baba 1.0-3.0 screen"], "held over the pauses between words")
    }

    func testTurningTheCameraOnWhileSpeakingHandsOverToTheScreen() {
        let readings = (0..<5).map { _ in page(trio, lit: ["Aoki"]) } + (0..<5).map { _ in page(trio, bars: ["Aoki"]) }
        XCTAssertEqual(times(cues(readings)), ["Aoki 0.2-1.0 ax", "Aoki 1.0-1.8 screen"])
    }

    func testTheTreeDecidesAsSoonAsItCanTellAgain() {
        // Aoki turns the camera off at 1.0 s. The bars just seen would be held for longer.
        let readings = (0..<5).map { _ in page(trio, bars: ["Aoki"]) } + (0..<5).map { _ in page(trio, lit: ["Aoki"]) }
        XCTAssertEqual(times(cues(readings)), ["Aoki 0.2-1.0 screen", "Aoki 1.0-1.8 ax"])
    }

    func testAnIconThatCannotBeSeenMakesEveryoneUnsure() {
        let readings = (0..<10).map { page(trio, bars: ["Baba"], unreadable: $0 >= 5 ? ["Chiba"] : []) }
        XCTAssertEqual(times(cues(readings)), ["Baba 0.2-1.0 screen"])
    }

    func testBarsFromBeforeThePageWasHiddenAreNotHeld() {
        let readings: [Reading?] = [page(trio), page(trio, bars: ["Baba"]), page(trio, bars: ["Baba"]), nil, page(trio), page(trio)]
        XCTAssertEqual(times(cues(readings)), ["Baba 0.2-0.4 screen"])
    }

    func testBarsThatStopMovingAreAFrozenWindow() {
        let readings = (0..<5).map { _ in page(trio, bars: ["Aoki"]) }
            + (0..<50).map { _ in page(trio, bars: ["Aoki"], sameMarkers: true) }
        XCTAssertEqual(times(cues(readings)), ["Aoki 0.2-0.8 screen"])
    }

    // MARK: 1 on 1

    func testOneOtherPersonGetsTheWholeRecording() {
        // Part of the call was hidden, and nobody was ever lit (cameras on).
        let readings: [Reading?] = (0..<10).map { _ in page(["Aoki", "Baba"], me: "Baba", unreadable: ["Aoki"]) }
            + Array(repeating: nil, count: 40)
        XCTAssertEqual(times(cues(readings)), ["Aoki 0.0-10.0 one-on-one"])
    }

    func testTheSmallWindowAloneDoesNotShowThatThereAreOnlyTwo() {
        let mini = (0..<20).map { _ in page(["Aoki", "Baba"], me: "Baba", in: .miniWindow) }
        XCTAssertEqual(times(cues(mini)), [], "a third person may have no tile in it")
        XCTAssertEqual(times(cues((0..<10).map { _ in page(["Aoki", "Baba"], me: "Baba") } + mini)), ["Aoki 0.0-6.0 one-on-one"])
    }

    func testWithoutKnowingWhoTheUserIsNobodyIsPicked() {
        XCTAssertEqual(times(cues((0..<10).map { _ in page(["Aoki", "Baba"]) })), [])
        XCTAssertEqual(times(cues((0..<10).map { _ in page(["Aoki"]) }, knownSelf: "Baba")), [],
                       "the user's own tile is missing, so the known name may be another account's")
    }

    func testAThirdPersonEndsOneOnOne() {
        let two = (0..<10).map { _ in page(["Aoki", "Baba"], me: "Baba") }
        XCTAssertEqual(times(cues(two + (0..<10).map { _ in page(trio, me: "Baba") })), [])
        XCTAssertEqual(times(cues(two + [page(["Aoki", "Baba"], me: "Baba", more: true)])), [], "ほか N 人")
    }

    // MARK: Who the user is

    func testTheUserIsTheTileThatFollowsTheMicrophoneButton() {
        var tracker = CueTracker()
        // Baba's tile follows the button through a change, one reading late. Aoki stays unmuted.
        let off = (0..<10).map { _ in page(["Aoki", "Baba"], muted: ["Baba"], micMuted: true) }
        let late = page(["Aoki", "Baba"], muted: ["Baba"], micMuted: false)
        let on = (0..<10).map { _ in page(["Aoki", "Baba"], micMuted: false) }
        XCTAssertEqual(times(run(&tracker, off + [late] + on)), ["Aoki 0.0-4.2 one-on-one"])
        XCTAssertEqual(tracker.learnedSelf, "Baba")
    }

    func testOneMatchingStateIsNotEnoughToBeTheUser() {
        // The user hides their own tile. Baba happens to be muted like the user; Aoki is not.
        var tracker = CueTracker()
        XCTAssertEqual(run(&tracker, (0..<20).map { _ in page(["Aoki", "Baba"], muted: ["Baba"], micMuted: true) }), [])
        XCTAssertNil(tracker.learnedSelf)
    }

    func testANameFromAnEarlierCallIsUsedUnlessTheMicrophoneSaysOtherwise() {
        XCTAssertEqual(times(cues((0..<10).map { _ in page(["Aoki", "Baba"], micMuted: false) }, knownSelf: "Baba")),
                       ["Aoki 0.0-2.0 one-on-one"])
        XCTAssertEqual(times(cues((0..<10).map { _ in page(["Aoki", "Baba"], muted: ["Baba"], micMuted: false) }, knownSelf: "Baba")), [])
    }
}
