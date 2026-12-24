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

    func testATermInAnyFormOfKanaIsFoundInAnyOther() throws {
        for forms in [["ガイド", "がいど", "ｶﾞｲﾄﾞ", "か\u{3099}いと\u{3099}"], ["パーティー", "ぱーてぃー", "ﾊﾟｰﾃｨｰ"], ["キロ", "きろ", "ｷﾛ", "㌔"]] {
            for typed in forms {
                var list = TermList()
                list.add(try XCTUnwrap(Term(written: "青葉\(typed)2")))
                list.add(try XCTUnwrap(Term(written: "Lumitra", readings: typed)))
                for query in forms { XCTAssertEqual(list.terms(matching: query).map(\.written), ["Lumitra", "青葉\(typed)2"], "\(query) in \(typed)") }
            }
        }
    }

    func testEveryFormOfKanaBecomesKatakanaAndNothingElseChanges() throws {
        func assert(_ text: String, becomes katakana: String, line: UInt = #line) {
            XCTAssertEqual(Array(text.inKatakana.unicodeScalars), Array(katakana.unicodeScalars), text, line: line)
        }
        assert("ぁあがぱっんゔゝゞゟ", becomes: "ァアガパッンヴヽヾヨリ")
        assert("ｱｶﾞﾊﾟｳﾞｧｯｬｰﾝ", becomes: "アガパヴァッャーン")
        assert("｢ｱ､ｲ･ｳ｡｣", becomes: "「ア、イ・ウ。」")
        assert("㋕㌔ヿ🈀", becomes: "カキロコトホカ")
        assert("か\u{3099}ｶ\u{3099}かﾞわ\u{3099}", becomes: "ガガガ\u{30F7}")
        assert("ｱﾞ漢ﾟ", becomes: "ア\u{3099}漢\u{309A}")
        assert("アー青aＡ１゛", becomes: "アー青aＡ１゛")
    }

    #if canImport(Darwin)
    /// Every kana, alone and before every mark and some other letters.
    func testKatakanaIsWhatMacOSMakesOfIt() {
        let blocks: [ClosedRange<UInt32>] = [0x3040...0x30FF, 0x31F0...0x31FF, 0x32D0...0x32FF, 0x3300...0x3357, 0xFF61...0xFF9F, 0x1F200...0x1F202]
        let after = ["", "\u{3099}", "\u{309A}", "ﾞ", "ﾟ", "゛", "゜", "ー", "ｰ", "か", "ハ", "ﾊ", "a", "漢"]
        for kana in blocks.joined().compactMap(Unicode.Scalar.init) {
            for text in after.flatMap({ [String(kana) + $0, $0 + String(kana)] }) {
                XCTAssertEqual(Array(text.inKatakana.unicodeScalars), text.applyingTransform(.hiraganaToKatakana, reverse: false).map { Array($0.unicodeScalars) }, text)
            }
        }
    }
    #endif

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
