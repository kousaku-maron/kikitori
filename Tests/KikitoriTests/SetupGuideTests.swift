import XCTest
@testable import Kikitori

/// Permission states a test sets by hand.
@MainActor
final class FakeSetupAccess: SetupAccess {
    var states: [SetupStep: SetupState]
    /// What the user answers when asked.
    var answers: [SetupStep: SetupState] = [:]
    var opened: [SetupStep] = []
    var keySaves = true

    init(_ microphone: SetupState, _ systemAudio: SetupState, _ apiKey: SetupState,
         speakerNames: SetupState = .done, screenReading: SetupState = .done) {
        states = [.microphone: microphone, .systemAudio: systemAudio, .transcription: apiKey,
                  .speakerNames: speakerNames, .screenReading: screenReading]
    }

    func state(of step: SetupStep) -> SetupState { states[step]! }
    func request(_ step: SetupStep) async { states[step] = answers[step] ?? .done }
    func openSettings(for step: SetupStep) { opened.append(step) }
    func saveKey(_ key: String) -> Bool {
        if keySaves { states[.transcription] = .done }
        return keySaves
    }
    func use(_ step: SetupStep, _ use: Bool) { states[step] = use ? .denied : .declined }
}

@MainActor
final class SetupGuideTests: XCTestCase {
    func testOpensOnlyWhenSomethingIsMissing() {
        XCTAssertTrue(SetupGuide(access: FakeSetupAccess(.needed, .needed, .needed)).isOpen)
        XCTAssertTrue(SetupGuide(access: FakeSetupAccess(.done, .denied, .done)).isOpen)
        XCTAssertFalse(SetupGuide(access: FakeSetupAccess(.done, .done, .done)).isOpen)
        XCTAssertFalse(SetupGuide(access: FakeSetupAccess(.done, .unknown, .done)).isOpen,
                       "a state macOS does not tell must not bring the guide up every time")
    }

    func testEachFinishedStepHandsOverToTheNextUntilComplete() async {
        let guide = SetupGuide(access: FakeSetupAccess(.needed, .needed, .needed))
        XCTAssertEqual(guide.current, .microphone)
        await guide.act(on: .microphone)
        XCTAssertEqual(guide.current, .systemAudio)
        await guide.act(on: .systemAudio)
        XCTAssertEqual(guide.current, .transcription)
        XCTAssertFalse(guide.isComplete)
        XCTAssertTrue(guide.saveKey(" sample \n"))
        XCTAssertNil(guide.current)
        XCTAssertTrue(guide.isComplete)
        XCTAssertTrue(guide.isOpen, "stays open to offer 録音開始")
    }

    func testARefusedPermissionSendsTheUserToSystemSettingsAndRecoversFromThere() async {
        let access = FakeSetupAccess(.needed, .done, .done)
        access.answers[.microphone] = .denied
        let guide = SetupGuide(access: access)
        await guide.act(on: .microphone)
        XCTAssertEqual(guide.state(of: .microphone), .denied)
        XCTAssertEqual(access.opened, [])
        await guide.act(on: .microphone)
        XCTAssertEqual(access.opened, [.microphone])
        access.states[.microphone] = .done
        guide.refresh()
        XCTAssertTrue(guide.isComplete)
    }

    func testAStepCanBeTakenOutOfOrder() async {
        let guide = SetupGuide(access: FakeSetupAccess(.needed, .needed, .needed))
        await guide.act(on: .transcription)
        XCTAssertEqual(guide.current, .transcription)
        _ = guide.saveKey("sample")
        XCTAssertEqual(guide.current, .microphone, "back to the first one missing")
    }

    func testAKeyThatIsBlankOrCannotBeSavedLeavesTheStepOpen() {
        let access = FakeSetupAccess(.done, .done, .needed)
        let guide = SetupGuide(access: access)
        XCTAssertFalse(guide.saveKey("  "))
        access.keySaves = false
        XCTAssertFalse(guide.saveKey("sample"))
        XCTAssertNotNil(guide.keyError)
        XCTAssertEqual(guide.current, .transcription)
        access.keySaves = true
        XCTAssertTrue(guide.saveKey("sample"))
        XCTAssertNil(guide.keyError)
    }

    func testClosedForNowAndReopenedFromTheMenu() {
        let guide = SetupGuide(access: FakeSetupAccess(.needed, .needed, .needed))
        guide.close()
        XCTAssertFalse(guide.isOpen)
        guide.open()
        XCTAssertTrue(guide.isOpen)
    }

    func testSpeakerNamesCanBeAllowedInSystemSettingsOrDeclinedForGood() async {
        let access = FakeSetupAccess(.done, .done, .done, speakerNames: .denied)
        let guide = SetupGuide(access: access)
        XCTAssertTrue(guide.isOpen)
        XCTAssertEqual(guide.current, .speakerNames)
        await guide.act(on: .speakerNames)
        XCTAssertEqual(access.opened, [.speakerNames])

        guide.decline(.speakerNames)
        XCTAssertTrue(guide.isComplete)
        XCTAssertFalse(SetupGuide(access: access).isOpen, "the next launch must not ask again")

        await guide.act(on: .speakerNames)
        XCTAssertEqual(guide.current, .speakerNames, "turned back on, and still without the permission")
    }

    func testReadingTheScreenIsAskedOnceThenLeadsToSystemSettingsOrIsDeclined() async {
        let access = FakeSetupAccess(.done, .done, .done, screenReading: .needed)
        access.answers[.screenReading] = .denied
        let guide = SetupGuide(access: access)
        XCTAssertEqual(guide.current, .screenReading)
        await guide.act(on: .screenReading)
        XCTAssertEqual(access.opened, [], "macOS asks by itself the first time")
        await guide.act(on: .screenReading)
        XCTAssertEqual(access.opened, [.screenReading])

        guide.decline(.screenReading)
        XCTAssertTrue(guide.isComplete)
        XCTAssertEqual(guide.state(of: .speakerNames), .done, "names still come from the page")
    }
}
