import Foundation

/// What the call is called and who is in it. Stricter than the rest of `Meet.extract`: these go into
/// the meeting as they are, so whatever is not surely a title or a person is left out.
extension Meet {
    /// The title of the calendar event. The tab ("Meet - <title>") and a heading of the page must
    /// agree on it, which no fixed text of Meet does. Nil for a call without an event, which Meet
    /// names after its code.
    static func title(in root: TreeNode, rules: MeetRules) -> String? {
        guard let tab = root.name, let mark = tab.range(of: rules.tabTitlePrefix, options: .regularExpression) else { return nil }
        let title = trim(String(tab[mark.upperBound...]))
        var isHeading = false
        root.forEach { if $0.role == .heading, let heading = $0.name, trim(heading) == title { isHeading = true } }
        guard isHeading, !rules.untitled.contains(title), title.range(of: "^\(callCode)$", options: [.regularExpression, .caseInsensitive]) == nil,
              !isOnlyDate(title) else { return nil }
        return title
    }

    /// Which call the address of a page names. It tells two calls apart, and is never saved.
    static func call(at url: String?) -> String? {
        guard let url, let start = url.range(of: "://")?.upperBound, let slash = url[start...].firstIndex(of: "/") else { return nil }
        let path = url[url.index(after: slash)...].prefix { !"?#".contains($0) }
        if let code = path.range(of: callCode, options: .regularExpression) { return String(path[code]) }
        return path.isEmpty ? nil : String(path)
    }

    /// The people on the page: the rows of those in the call in the people panel, and the tiles.
    static func people(in root: TreeNode, tiles: [(name: String, node: TreeNode)], rules: MeetRules) -> [String] {
        let listRe = rules.peopleListPatterns.map(regex)
        let inCallRe = rules.inCallSectionPatterns.map(regex)
        let tileRe = rules.tileButtonPatterns.map(regex)
        let moreRe = rules.morePeoplePatterns.map(regex)
        let presentationRe = rules.presentationPatterns.map(regex)
        var people: [String] = []
        // Spelled as in `participants`, or the same person would have two names.
        func add(_ name: String?) {
            guard let name, name.contains(where: \.isLetter), !rules.notPeople.contains(trim(name)),
                  matchAny(presentationRe, name) == nil, matchAny(moreRe, name) == nil, !people.contains(name) else { return }
            people.append(name)
        }

        // Another section of the panel may list people who are not in the call.
        func readPanel(_ node: TreeNode, section: String?) {
            let section = node.role == .region ? node.name : section
            if node.role == .list, let name = node.name, matchAny(listRe, name) != nil {
                guard let section, matchAny(inCallRe, section) != nil else { return }
                // A row without a button is a heading, such as 「音声を統合済み」.
                for row in node.children where row.contains(where: { $0.role == .button }) { add(row.name ?? row.texts.first) }
            } else {
                node.children.forEach { readPanel($0, section: section) }
            }
        }
        readPanel(root, section: nil)

        for tile in tiles {
            if !rules.tileClasses.isDisjoint(with: tile.node.classes) {
                // The tile of those without a tile.
                guard !tile.node.texts.contains(where: { matchAny(moreRe, $0) != nil }) else { continue }
                // The tile of a shared screen has its text only in a button.
                add(tile.node.textsOutsideButtons.first)
            } else if tile.node.contains(where: { $0.role == .button && $0.name.flatMap { firstMatch(tileRe, $0) } == tile.name }) {
                add(tile.name)
            }
        }
        return people
    }

    private static let callCode = "[a-z]{3}-[a-z]{4}-[a-z]{3}"

    private static func trim(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Numbers with nothing but the words of a date or a time around them.
    private static func isOnlyDate(_ text: String) -> Bool {
        let words = #"(?i)\b(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\b|\b(mon|tue|wed|thu|fri|sat|sun)[a-z]*\b|\b(am|pm|at|jst|utc|gmt)\b|[月火水木金土日]曜日?|午前|午後|[年月日時分秒月火水木金土]"#
        let rest = text.replacingOccurrences(of: "[0-9]+", with: " ", options: .regularExpression)
            .replacingOccurrences(of: words, with: " ", options: .regularExpression)
        return !rest.contains(where: \.isLetter)
    }
}

extension TreeNode {
    func contains(where matches: (TreeNode) -> Bool) -> Bool { matches(self) || children.contains { $0.contains(where: matches) } }

    var textsOutsideButtons: [String] {
        if role == .button { return [] }
        return (role == .text ? [name].compactMap { $0 } : []) + children.flatMap(\.textsOutsideButtons)
    }
}
