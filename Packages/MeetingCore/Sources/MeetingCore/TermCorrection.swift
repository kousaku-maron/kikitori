/// A mistake seen in a transcript, and how it should have been written. In the dictionary it is one
/// more reading of the term, so the rules of `Term` and `TermList` hold for it as they are.
public struct TermCorrection: Equatable {
    /// As the transcript has it. May be blank, which leaves an ordinary new term.
    public var mistake: String
    public var written = ""
    /// More readings, typed as in the settings: 「あおばだい、アオバダイ」.
    public var readings = ""

    public init(mistake: String = "") { self.mistake = mistake }

    /// Why there is nothing to add yet.
    public enum Problem: Error, Equatable {
        case nothingWritten
        case sameAsWritten
        /// The mistake holds a mark that separates readings, so the settings would take it for several.
        case severalReadings
        /// The term has all of these readings.
        case alreadyThere(Term)
    }

    /// What to `add` to the list.
    public func term(for list: TermList) -> Result<Term, Problem> {
        guard let typed = Term(written: written, readings: readings),
              let term = Term(written: written, readings: typed.readings + [mistake]) else { return .failure(.nothingWritten) }
        if let wrong = Term(written: mistake) {
            if wrong.written == term.written { return .failure(.sameAsWritten) }
            if wrong.written.contains(where: Term.separatesReadings) { return .failure(.severalReadings) }
        }
        if let known = known(in: list), term.readings.allSatisfy(known.readings.contains) { return .failure(.alreadyThere(known)) }
        return .success(term)
    }

    /// The term that gets the readings, when there is one with this written form.
    public func known(in list: TermList) -> Term? {
        guard let written = Term(written: written)?.written else { return nil }
        return list.terms.first { $0.written == written }
    }

    /// Another term that the mistake becomes until now. The newest term wins, which will be this one.
    public func rival(in list: TermList) -> Term? {
        guard let mistake = Term(written: mistake)?.written.inKatakana else { return nil }
        let known = known(in: list)
        return list.terms.first { term in term.id != known?.id && ([term.written] + term.readings).contains { $0.inKatakana == mistake } }
    }

    /// A reading in hiragana is looked for as katakana, and one this short by nothing but its letters,
    /// so that it is not found inside everyday words. The hiragana in the transcript then stays.
    public var isShortHiragana: Bool {
        guard let mistake = Term(written: mistake)?.written, mistake.count < 5 else { return false }
        return mistake != mistake.inKatakana && mistake.unicodeScalars.allSatisfy { (0x3040...0x30FF).contains($0.value) }
    }
}
