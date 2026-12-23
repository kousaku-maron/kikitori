import CoreAudio
import HaasCoreML
import XCTest
@testable import Kikitori
@testable import MeetingCore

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

    func testAnErrorOfTheSystemIsAShortJapaneseSentence() throws {
        let wrapped = NSError(domain: NSCocoaErrorDomain, code: CocoaError.Code.fileWriteUnknown.rawValue,
                              userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))])
        for (error, words) in [
            (CocoaError(.fileWriteOutOfSpace), "ディスクの空きが足りません。"),
            (wrapped, "ディスクの空きが足りません。"),
            (POSIXError(.EACCES), "ファイルを読み書きする許可がありません。"),
            (CocoaError(.fileWriteVolumeReadOnly), "書き込めないディスクです。"),
            (CocoaError(.fileReadNoSuchFile), "ファイルかフォルダが見つかりません。"),
            (URLError(.timedOut), "通信できませんでした。"),
            (NSError(domain: "sample", code: 7, userInfo: [NSLocalizedDescriptionKey: "The operation failed."]), "macOS のエラーです。sample 7。"),
            (CoreAudioError(status: kAudioHardwareBadDeviceError, operation: "find"), "マイクが見つかりません。"),
            (HaasError.missingFile("decoder.bin"), "モデルのファイルが足りません。"),
        ] as [(Error, String)] {
            XCTAssertEqual(Notice.reason(error), words)
        }
        XCTAssertThrowsError(try JSONDecoder().decode(TermList.self, from: Data("[".utf8))) { XCTAssertEqual(Notice.reason($0), "ファイルの中身を読めません。") }
    }

    @MainActor
    func testADictionaryThatCannotBeSavedSaysWhyInJapanese() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            try? FileManager.default.removeItem(at: folder)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        let book = TermBook(store: TermStore(directory: folder))
        book.update { _ in }
        XCTAssertEqual(book.error?.text, "ファイルを読み書きする許可がありません。")
    }
}
