import Foundation

/// The texts that test data may hold (Scenes/allowed-texts.txt). Everything else may be someone's
/// name, so a text that is not on the list fails the tests, and the recording tools never write it.
public struct AllowedTexts: Sendable {
    public enum Section: String, CaseIterable, Sendable {
        /// What Meet and the browser write. `{name}` stands for a person and `{n}` for a number. The
        /// only section that the recording tools keep.
        case meet
        /// Names that fixtures made up.
        case names
        /// What the scripts of the scenes say, and what the model heard.
        case speech
        /// Notes, file names, and values of the test data itself.
        case data
        /// `SHA-256  path` of files that cannot be read as a list of texts.
        case files
    }

    /// Written instead of a text that is not on the list.
    public static let hidden = "[not on the list of allowed texts]"

    private var texts: [Section: Set<String>] = [:]
    /// The texts of `meet` with a `{name}` or a `{n}`.
    private var templates: [NSRegularExpression] = []

    public struct Malformed: Error, CustomStringConvertible { public var description: String }

    public init(_ list: String) throws {
        var section: Section?
        for (i, line) in list.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let line = Self.trim(String(line))
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("["), line.hasSuffix("]") {
                section = Section(rawValue: String(line.dropFirst().dropLast()))
                if section == nil { throw Malformed(description: "line \(i + 1): unknown section") }
                continue
            }
            guard let section else { throw Malformed(description: "line \(i + 1): a text before the first section") }
            guard section == .meet, line.contains("{") else { texts[section, default: []].insert(line); continue }
            let pattern = NSRegularExpression.escapedPattern(for: line)
                .replacingOccurrences(of: #"\{name\}"#, with: "(.+)").replacingOccurrences(of: #"\{n\}"#, with: "[0-9]{1,3}")
            if pattern == "(.+)" { throw Malformed(description: "line \(i + 1): this would allow everything") }
            templates.append(try NSRegularExpression(pattern: "^\(pattern)$"))
        }
    }

    /// The list of this repository.
    public static func ofRepository() throws -> AllowedTexts {
        let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try AllowedTexts(String(contentsOf: package.appendingPathComponent("Scenes/allowed-texts.txt"), encoding: .utf8))
    }

    public func holds(_ text: String, in sections: Section...) -> Bool {
        sections.contains { texts[$0]?.contains(Self.trim(text)) == true }
    }

    /// Whether test data may hold `text` where Meet writes something.
    public func allows(_ text: String) -> Bool {
        let text = Self.trim(text)
        return text == Self.hidden || isFixed(text) || isName(text) || personIn(text).map { isName($0.name) } == true
    }

    /// Whether `text` says nothing about anybody: empty, a small number, a time, or words of Meet.
    func isFixed(_ text: String) -> Bool {
        let text = Self.trim(text)
        return text.isEmpty || holds(text, in: .meet) || Self.matches(text, #"^([0-9]{1,3}|[0-9]{1,2}(:[0-9]{2}){1,2}( [AP]M)?)$"#)
            || templates.contains { $0.numberOfCaptureGroups == 0 && $0.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil }
    }

    /// `Participant A` to `Participant Z`, or a made-up name.
    func isName(_ text: String) -> Bool { Self.isLetter(text) || holds(text, in: .names) }

    static func isLetter(_ text: String) -> Bool { matches(text, "^Participant [A-Z]$") }

    /// The person that a text of Meet names, and where.
    func personIn(_ text: String) -> (name: String, range: Range<String.Index>)? {
        for template in templates where template.numberOfCaptureGroups == 1 {
            if let match = template.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
               let range = Range(match.range(at: 1), in: text) { return (String(text[range]), range) }
        }
        return nil
    }

    /// White space around a text means nothing. Meet puts no-break spaces there.
    static func trim(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    static func matches(_ text: String, _ pattern: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }
}
