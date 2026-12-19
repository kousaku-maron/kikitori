import XCTest
@testable import Kikitori

final class NoticeTests: XCTestCase {
    func testAnErrorWhileRecordingFirstSaysThatTheRecordingGoesOn() {
        let offline = Notice.whileRecording(URLError(.notConnectedToInternet))
        XCTAssertEqual(offline.title, "録音は続いています")
        XCTAssertTrue(offline.text.hasPrefix("インターネットにつながっていません。"))
        XCTAssertNil(offline.action, "nothing to do but wait")
    }

    func testAMissingOrRefusedKeyLeadsToTheSettings() {
        for error in [TranscriptionError.missingAPIKey, .missingLocalModel, .http(status: 401, body: "")] {
            XCTAssertEqual(Notice.failed("x", error, action: .retranscribe).action, .openSettings)
        }
        XCTAssertEqual(Notice.failed("x", TranscriptionError.rateLimited(retryAfter: 3), action: .retranscribe).action, .retranscribe)
    }

    func testWhatGroqAnswersStaysOutOfTheWords() {
        XCTAssertFalse(Notice.reason(TranscriptionError.http(status: 500, body: "internal secret")).contains("secret"))
    }

    func testAnErrorInTheAppsOwnWordsKeepsThem() {
        struct Own: Error, CustomStringConvertible { let description = "マイクが見つかりません。" }
        XCTAssertEqual(Notice.reason(Own()), "マイクが見つかりません。")
    }
}
