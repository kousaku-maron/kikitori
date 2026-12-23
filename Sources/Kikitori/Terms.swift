import Foundation
import HaasCoreML

/// A name or a word that the model should write as the user does.
struct Term: Codable, Equatable, Identifiable {
    var id = UUID()
    /// How it is written in the transcript.
    private(set) var written: String
    /// How it is said, as the user typed it: 「ハース」 or 「はーす」. May be empty.
    private(set) var readings: [String]

    /// nil when nothing is left of `written` without its spaces.
    init?(written: String, readings: [String] = []) {
        self.written = Self.cleaned(written)
        guard !self.written.isEmpty else { return nil }
        self.readings = readings.map(Self.cleaned).reduce(into: []) { kept, reading in
            if !reading.isEmpty, !kept.contains(reading) { kept.append(reading) }
        }
    }

    /// `readings` as one text, the way they are typed and shown.
    init?(written: String, readings: String) {
        self.init(written: written, readings: readings.split(whereSeparator: { "、,，;；\n".contains($0) }).map(String.init))
    }

    var readingsText: String { readings.joined(separator: "、") }

    private static func cleaned(_ text: String) -> String {
        text.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces.union(.controlCharacters)).precomposedStringWithCanonicalMapping
    }
}

/// `terms.json`. Next to the meeting folders and not in them, so it is never exported or synced.
struct TermList: Codable, Equatable {
    static let currentVersion = 1

    private(set) var version = currentVersion
    /// The newest first. Each written form is there once.
    private(set) var terms: [Term] = []

    /// Puts the term first. One that is there already keeps its readings and gets the new ones too.
    mutating func add(_ term: Term) {
        let old = terms.first { $0.written == term.written }
        terms.removeAll { $0.written == term.written }
        terms.insert(Term(written: term.written, readings: (old?.readings ?? []) + term.readings) ?? term, at: 0)
    }

    /// Changes a term in its place. Another one with the same written form goes.
    mutating func replace(_ id: Term.ID, with term: Term) {
        guard let index = terms.firstIndex(where: { $0.id == id }) else { return }
        terms[index] = term
        terms[index].id = id
        terms.removeAll { $0.written == term.written && $0.id != id }
    }

    /// The terms whose word or reading has `query` in it, whether that is typed in hiragana or in katakana.
    func terms(matching query: String) -> [Term] {
        let wanted = query.trimmingCharacters(in: .whitespaces).inKatakana
        guard !wanted.isEmpty else { return terms }
        return terms.filter { term in ([term.written] + term.readings).contains { $0.inKatakana.localizedStandardContains(wanted) } }
    }

    mutating func remove(_ id: Term.ID) { terms.removeAll { $0.id == id } }

    /// What a hand edit could leave behind goes: blank words, and words that are there twice.
    fileprivate var normalized: TermList {
        var list = TermList()
        for term in terms.reversed() { if let term = Term(written: term.written, readings: term.readings) { list.add(term) } }
        return list
    }
}

/// Reads and writes `terms.json`. A file that this version cannot read is moved aside, as
/// `folders.json` is, so that the next change does not destroy it.
struct TermStore {
    static let fileName = "terms.json"
    static let brokenFileName = "terms.json.broken"

    var directory = AppEdition.current.dataDirectory

    func load() -> TermList {
        let file = directory.appendingPathComponent(Self.fileName)
        guard let data = try? Data(contentsOf: file) else { return TermList() }
        if let list = try? JSONDecoder().decode(TermList.self, from: data), list.version == TermList.currentVersion { return list.normalized }
        log.error("terms.json is unreadable; moved aside to \(Self.brokenFileName, privacy: .public)")
        let broken = directory.appendingPathComponent(Self.brokenFileName)
        try? FileManager.default.removeItem(at: broken)
        try? FileManager.default.moveItem(at: file, to: broken)
        return TermList()
    }

    func save(_ list: TermList) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try MeetingStore.writeAtomically(try encoder.encode(list), named: Self.fileName, in: directory)
    }
}

/// The terms as the settings show them. A transcriber takes the ones on disk when it is made, so a
/// change counts from the next recording or final pass.
@MainActor
final class TermBook: ObservableObject {
    @Published private(set) var list: TermList
    @Published private(set) var error: Notice?
    private let store: TermStore

    init(store: TermStore = TermStore()) {
        self.store = store
        list = store.load()
    }

    func update(_ change: (inout TermList) -> Void) {
        change(&list)
        do {
            try store.save(list)
            error = nil
        } catch {
            self.error = .failed("用語を保存できませんでした", error)
        }
    }
}

extension Vocabulary {
    /// nil without terms, which leaves the model as it is.
    init?(_ terms: [Term]) {
        guard !terms.isEmpty, let vocabulary = try? Vocabulary(terms.map { ($0.written, $0.readings.map(Self.asHeard)) }) else { return nil }
        self = vocabulary
    }

    /// A reading in hiragana goes to the model in katakana. In hiragana it would also be found inside
    /// everyday words, 「ただ」 in 「ただし」 for one (experiments/terms/README.md).
    private static func asHeard(_ reading: String) -> String {
        let isKana = reading.unicodeScalars.allSatisfy { (0x3040...0x30FF).contains($0.value) }
        return isKana ? reading.inKatakana : reading
    }
}

private extension String {
    var inKatakana: String { applyingTransform(.hiraganaToKatakana, reverse: false) ?? self }
}
