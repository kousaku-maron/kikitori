import XCTest
@testable import MeetingCore

final class TermCorrectionTests: XCTestCase {
    private func correction(_ mistake: String, _ written: String, _ readings: String = "") -> TermCorrection {
        var correction = TermCorrection(mistake: mistake)
        (correction.written, correction.readings) = (written, readings)
        return correction
    }

    private func list(_ terms: (String, String)...) throws -> TermList {
        var list = TermList()
        for (written, readings) in terms { list.add(try XCTUnwrap(Term(written: written, readings: readings))) }
        return list
    }

    func testTheMistakeBecomesAReadingOfTheTerm() throws {
        let term = try correction(" 青葉大\n", "青葉台", "あおばだい、青葉大").term(for: TermList()).get()
        XCTAssertEqual(term.written, "青葉台")
        XCTAssertEqual(term.readings, ["あおばだい", "青葉大"], "each reading is there once")
        XCTAssertEqual(try correction("", "青葉台").term(for: TermList()).get().readings, [], "a term needs no reading")
    }

    func testATermThatIsThereGetsOneMoreReading() throws {
        var list = try list(("青葉台", "あおばだい"), ("Lumitra", "るみとら"))
        let correction = correction("青葉大", "青葉台")
        XCTAssertEqual(correction.known(in: list)?.readings, ["あおばだい"])
        list.add(try correction.term(for: list).get())
        XCTAssertEqual(list.terms.map { "\($0.written)=\($0.readingsText)" }, ["青葉台=あおばだい、青葉大", "Lumitra=るみとら"])
        XCTAssertEqual(correction.term(for: list), .failure(.alreadyThere(list.terms[0])))
        XCTAssertNoThrow(try self.correction("青葉大", "青葉台", "アオバダイ").term(for: list).get(), "one of its readings is new")
    }

    func testWhatCannotBeAddedSaysWhy() {
        XCTAssertEqual(correction("青葉大", " ").term(for: TermList()), .failure(.nothingWritten))
        XCTAssertEqual(correction("青葉台", "青葉台 ").term(for: TermList()), .failure(.sameAsWritten))
        for mistake in ["青葉、大", "青葉,大", "青葉；大"] {
            XCTAssertEqual(correction(mistake, "青葉台").term(for: TermList()), .failure(.severalReadings), mistake)
        }
    }

    func testAMistakeThatBecomesAnotherTermIsNoticed() throws {
        let list = try list(("青葉大", ""), ("Lumitra", "ルミトラ"))
        XCTAssertEqual(correction("青葉大", "青葉台").rival(in: list)?.written, "青葉大")
        XCTAssertEqual(correction("るみとら", "Lumitora").rival(in: list)?.written, "Lumitra")
        XCTAssertNil(correction("ルミトラ", "Lumitra").rival(in: list), "that is the term itself")
        XCTAssertNil(correction("", "青葉台").rival(in: list))
    }

    func testOnlyAShortWordInHiraganaMayStayAsItIs() {
        for mistake in ["きり", "はーす"] { XCTAssertTrue(correction(mistake, "霧").isShortHiragana, mistake) }
        for mistake in ["", "キリ", "青葉", "きり浜", "きりはまけ", "abc"] { XCTAssertFalse(correction(mistake, "霧").isShortHiragana, mistake) }
    }
}
