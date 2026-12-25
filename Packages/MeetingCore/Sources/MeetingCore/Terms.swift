import Foundation

/// A name or a word that the model should write as the user does.
public struct Term: Codable, Equatable, Identifiable {
    public var id = UUID()
    /// How it is written in the transcript.
    public private(set) var written: String
    /// How it is said, as the user typed it: 「ハース」 or 「はーす」. May be empty.
    public private(set) var readings: [String]

    /// nil when nothing is left of `written` without its spaces.
    public init?(written: String, readings: [String] = []) {
        self.written = Self.cleaned(written)
        guard !self.written.isEmpty else { return nil }
        self.readings = readings.map(Self.cleaned).reduce(into: []) { kept, reading in
            if !reading.isEmpty, !kept.contains(reading) { kept.append(reading) }
        }
    }

    /// `readings` as one text, the way they are typed and shown.
    public init?(written: String, readings: String) {
        self.init(written: written, readings: readings.split(whereSeparator: Self.separatesReadings).map(String.init))
    }

    static func separatesReadings(_ letter: Character) -> Bool { "、,，;；\n".contains(letter) }

    public var readingsText: String { readings.joined(separator: "、") }

    private static func cleaned(_ text: String) -> String {
        text.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces.union(.controlCharacters)).precomposedStringWithCanonicalMapping
    }
}

/// `terms.json`. Next to the meeting folders and not in them, so it is never exported or synced.
public struct TermList: Codable, Equatable {
    static let currentVersion = 1

    private(set) var version = currentVersion
    /// The newest first. Each written form is there once.
    public private(set) var terms: [Term] = []

    /// Puts the term first. One that is there already keeps its readings and gets the new ones too.
    public mutating func add(_ term: Term) {
        let old = terms.first { $0.written == term.written }
        terms.removeAll { $0.written == term.written }
        terms.insert(Term(written: term.written, readings: (old?.readings ?? []) + term.readings) ?? term, at: 0)
    }

    /// Changes a term in its place. Another one with the same written form goes.
    public mutating func replace(_ id: Term.ID, with term: Term) {
        guard let index = terms.firstIndex(where: { $0.id == id }) else { return }
        terms[index] = term
        terms[index].id = id
        terms.removeAll { $0.written == term.written && $0.id != id }
    }

    /// The terms whose word or reading has `query` in it, whether that is typed in hiragana or in katakana.
    public func terms(matching query: String) -> [Term] {
        let wanted = query.trimmingCharacters(in: .whitespaces).inKatakana
        guard !wanted.isEmpty else { return terms }
        return terms.filter { term in ([term.written] + term.readings).contains { $0.inKatakana.localizedStandardContains(wanted) } }
    }

    public mutating func remove(_ id: Term.ID) { terms.removeAll { $0.id == id } }

    /// What a hand edit could leave behind goes: blank words, and words that are there twice.
    fileprivate var normalized: TermList {
        var list = TermList()
        for term in terms.reversed() { if let term = Term(written: term.written, readings: term.readings) { list.add(term) } }
        return list
    }
}

/// Reads and writes `terms.json`. A file that this version cannot read is moved aside, as
/// `folders.json` is, so that the next change does not destroy it.
public struct TermStore {
    static let fileName = "terms.json"
    static let brokenFileName = "terms.json.broken"

    let directory: URL

    public init(directory: URL = AppEdition.current.dataDirectory) { self.directory = directory }

    public func load() -> TermList {
        let file = directory.appendingPathComponent(Self.fileName)
        guard let data = try? Data(contentsOf: file) else { return TermList() }
        if let list = try? JSONDecoder().decode(TermList.self, from: data), list.version == TermList.currentVersion { return list.normalized }
        log.error("terms.json is unreadable; moved aside to \(Self.brokenFileName, privacy: .public)")
        let broken = directory.appendingPathComponent(Self.brokenFileName)
        try? FileManager.default.removeItem(at: broken)
        try? FileManager.default.moveItem(at: file, to: broken)
        return TermList()
    }

    public func save(_ list: TermList) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try MeetingStore.writeAtomically(try encoder.encode(list), named: Self.fileName, in: directory)
    }
}

extension String {
    /// As `applyingTransform(.hiraganaToKatakana)`, which Linux does not have: hiragana and every other
    /// form of kana, 「ｶﾞ」 and 「㌔」 too, become plain katakana. The rest is only composed (NFC).
    public var inKatakana: String {
        var letters = String.UnicodeScalarView()
        for written in unicodeScalars {
            let plain = written.isKanaInAnotherForm ? String(written).precomposedStringWithCompatibilityMapping : String(written)
            for letter in plain.unicodeScalars {
                switch letter {
                case "\u{3041}"..."\u{3094}", "\u{309D}"..."\u{309E}": letters.append(Unicode.Scalar(letter.value + 0x60) ?? letter)
                default: letters.append(letter)
                }
            }
        }
        // Last, because a mark may join its letter only as katakana: there is a ヷ, but no such hiragana.
        return String(letters).precomposedStringWithCanonicalMapping
    }
}

private extension Unicode.Scalar {
    /// ゟ, ヿ, those in circles, those of a word in one letter, the half-width ones with their marks and
    /// punctuation, and 🈀.
    var isKanaInAnotherForm: Bool {
        switch self {
        case "\u{309F}", "\u{30FF}", "\u{32D0}"..."\u{32FE}", "\u{3300}"..."\u{3357}", "\u{FF61}"..."\u{FF9F}", "\u{1F200}": true
        default: false
        }
    }
}
