import XCTest
@testable import Kikitori

@MainActor
final class UpdateGateTests: XCTestCase {
    private var checks = 0
    private var installs = 0
    private var quits = 0
    private lazy var gate = UpdateGate(checkAgain: { self.checks += 1 })

    private func postpones() -> Bool { gate.postpones { self.installs += 1 } }
    private func mayQuit() -> Bool { gate.mayQuit { self.quits += 1 } }

    func testAnIdleAppChecksAndInstallsAtOnce() {
        XCTAssertTrue(gate.mayCheck())
        XCTAssertFalse(postpones())
        XCTAssertTrue(mayQuit())
    }

    func testAnUpdateAgreedToWhileRecordingIsInstalledOnceWhenTheWorkEnds() {
        gate.isBusy = true
        XCTAssertTrue(postpones())
        XCTAssertEqual(installs, 0)
        gate.isBusy = false
        XCTAssertEqual(installs, 1)
        XCTAssertTrue(mayQuit())
        gate.isBusy = true
        gate.isBusy = false
        XCTAssertEqual(installs, 1)
    }

    func testACheckWhileRecordingRunsOnceAfterwards() {
        gate.isBusy = true
        XCTAssertFalse(gate.mayCheck())
        // Sparkle ends the refused check.
        gate.updateEnded()
        XCTAssertFalse(gate.mayCheck())
        XCTAssertEqual(checks, 0)
        gate.isBusy = false
        XCTAssertEqual(checks, 1)
        gate.isBusy = true
        gate.isBusy = false
        XCTAssertEqual(checks, 1)
    }

    func testARecordingStartedJustBeforeTheRelaunchHoldsItBack() {
        XCTAssertFalse(postpones())
        gate.isBusy = true
        XCTAssertFalse(mayQuit())
        XCTAssertEqual(quits, 0)
        gate.isBusy = false
        XCTAssertEqual(quits, 1)
        XCTAssertTrue(mayQuit())
    }

    func testTheUserCanAlwaysQuitWhileRecording() {
        gate.isBusy = true
        XCTAssertTrue(mayQuit())
        XCTAssertTrue(postpones())
        XCTAssertTrue(mayQuit())
    }

    func testAfterAFailedUpdateAQuitIsTheUsersOwn() {
        XCTAssertFalse(postpones())
        gate.updateEnded()
        gate.isBusy = true
        XCTAssertTrue(mayQuit())
    }
}
