import XCTest
@testable import Kikitori

final class NoticeTests: XCTestCase {
    func testAnErrorWhileRecordingFirstSaysThatTheRecordingGoesOn() {
        let broken = Notice.whileRecording(TranscriptionError.modelFailed("sample"))
        XCTAssertEqual(broken.title, "録音は続いています")
        XCTAssertNil(broken.action, "nothing to do but wait")
    }

    func testAMissingModelLeadsToTheSettingsAndLeavesTheTextForLater() {
        XCTAssertEqual(Notice.failed("x", TranscriptionError.missingModel, action: .retranscribe).action, .openSettings(.model))
        XCTAssertEqual(Notice.failed("x", TranscriptionError.modelFailed("sample"), action: .retranscribe).action, .retranscribe)
        let recording = Notice.whileRecording(TranscriptionError.missingModel)
        XCTAssertEqual(recording.action, .openSettings(.model))
        XCTAssertTrue(recording.text.contains("あとから清書できます"))
    }

    func testAnErrorInTheAppsOwnWordsKeepsThem() {
        struct Own: Error, CustomStringConvertible { let description = "マイクが見つかりません。" }
        XCTAssertEqual(Notice.reason(Own()), "マイクが見つかりません。")
    }
}
