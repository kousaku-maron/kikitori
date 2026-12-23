import XCTest
@testable import MeetingCore

final class TermsTests: XCTestCase {
    private var directory: URL!

    override func setUp() { directory = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-terms-\(UUID().uuidString)") }
    override func tearDown() { try? FileManager.default.removeItem(at: directory) }

    func testATermIsCleanedAndNeedsAWrittenForm() throws {
        let term = try XCTUnwrap(Term(written: " 霧浜\n計画 ", readings: "きりはまけいかく、 ,キリハマ，きりはまけいかく"))
        XCTAssertEqual(term.written, "霧浜 計画")
        XCTAssertEqual(term.readings, ["きりはまけいかく", "キリハマ"])
        XCTAssertEqual(term.readingsText, "きりはまけいかく、キリハマ")
        XCTAssertEqual(try XCTUnwrap(Term(written: "Haas", readings: "")).readings, [])
        XCTAssertNil(Term(written: " \n", readings: "はーす"))
        XCTAssertNil(Term(written: "\u{1C}"), "the model would refuse the whole list for it")
    }

    func testEachWordIsThereOnceAndTheNewestIsFirst() throws {
        var list = TermList()
        for (written, readings) in [("Haas", "はーす"), ("Norvexa", ""), ("Haas", "ハース")] { list.add(try XCTUnwrap(Term(written: written, readings: readings))) }
        XCTAssertEqual(list.terms.map(\.written), ["Haas", "Norvexa"])
        XCTAssertEqual(list.terms[0].readings, ["はーす", "ハース"])

        let id = list.terms[1].id
        list.replace(id, with: try XCTUnwrap(Term(written: "Lumitra", readings: "るみとら")))
        XCTAssertEqual(list.terms.map(\.written), ["Haas", "Lumitra"])
        XCTAssertEqual(list.terms[1].id, id)
        list.replace(id, with: try XCTUnwrap(Term(written: "Haas")))
        XCTAssertEqual(list.terms.map(\.id), [id], "two of the same become one")
        list.remove(id)
        XCTAssertEqual(list.terms, [])
    }

    func testATermIsFoundByHowItIsWrittenOrSaidInEitherKana() throws {
        var list = TermList()
        for (written, readings) in [("青葉台", "あおばだい"), ("Lumitra", "ルミトラ"), ("K-Loom", "")] { list.add(try XCTUnwrap(Term(written: written, readings: readings))) }
        func found(_ query: String) -> [String] { list.terms(matching: query).map(\.written) }
        XCTAssertEqual(found("青葉"), ["青葉台"])
        XCTAssertEqual(found("アオバ"), ["青葉台"])
        XCTAssertEqual(found("るみ"), ["Lumitra"])
        XCTAssertEqual(found("k-loom"), ["K-Loom"])
        XCTAssertEqual(found("みどり"), [])
        XCTAssertEqual(found(" "), ["K-Loom", "Lumitra", "青葉台"], "nothing asked, nothing hidden")
    }

    func testHiraganaBecomesKatakanaAndNothingElseChanges() throws {
        XCTAssertEqual("ぁあがぱっんゔゝゞ".inKatakana, "ァアガパッンヴヽヾ")
        XCTAssertEqual("アー青a゛".inKatakana, "アー青a゛")
        XCTAssertEqual(Array("か\u{3099}".inKatakana.unicodeScalars), ["ガ"], "a mark typed apart joins its letter")
        #if canImport(Darwin)
        for value in UInt32(0x3041)...0x309E {
            let letter = String(try XCTUnwrap(Unicode.Scalar(value)))
            XCTAssertEqual(letter.inKatakana, letter.applyingTransform(.hiraganaToKatakana, reverse: false), letter)
        }
        #endif
    }

    func testTheListIsKeptAndABrokenFileIsMovedAside() throws {
        let store = TermStore(directory: directory)
        XCTAssertEqual(store.load(), TermList())
        var list = TermList()
        for written in ["Haas", "霧浜計画"] { list.add(try XCTUnwrap(Term(written: written, readings: "はーす"))) }
        try store.save(list)
        XCTAssertEqual(store.load().terms.map(\.written), ["霧浜計画", "Haas"])

        for broken in ["{", #"{"version":2,"terms":[]}"#] {
            try Data(broken.utf8).write(to: directory.appendingPathComponent(TermStore.fileName))
            XCTAssertEqual(store.load(), TermList())
            XCTAssertEqual(try String(contentsOf: directory.appendingPathComponent(TermStore.brokenFileName), encoding: .utf8), broken)
        }
    }

    func testTheTermsAreApartFromTheMeetingsAndFromTheOtherEdition() {
        XCTAssertEqual(TermStore().directory, AppEdition.development.dataDirectory)
        XCTAssertNotEqual(AppEdition.development.dataDirectory, AppEdition.release.dataDirectory)
        XCTAssertNotEqual(TermStore().directory, MeetingStore.meetingsRoot)
    }
}
