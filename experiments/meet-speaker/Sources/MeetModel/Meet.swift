import Foundation

/// What one look at the Meet tab says.
public struct Reading: Codable, Equatable, Sendable {
    public var participants: [String]
    public var speaking: [String]

    public init(participants: [String], speaking: [String]) {
        self.participants = participants
        self.speaking = speaking
    }
}

/// The markers the rules look for. Every value here is a guess until it is checked against a real
/// Meet trace; see the candidate list in README.md. Accessibility text comes first, classes last.
public struct MeetRules: Sendable {
    /// Accessible names of buttons on a participant tile. Group 1 is the participant's name.
    public var tileButtonPatterns: [String]
    /// Accessible names of the people panel's list.
    public var peopleListPatterns: [String]
    /// Accessible name or description that says someone is speaking. Group 1, when present, is the name.
    public var speakingPatterns: [String]
    /// Classes on a tile's audio indicator, and the class it carries while that person is silent.
    public var indicatorClasses: Set<String>
    public var silentClasses: Set<String>

    public static let `default` = MeetRules(
        tileButtonPatterns: [
            #"^More options for (.+)$"#, #"^(.+) のその他の操作$"#,
            #"^Pin (.+) to your main screen\.?$"#, #"^(.+) をメイン画面に固定$"#,
        ],
        peopleListPatterns: [#"^Participants$"#, #"^In call$"#, #"^参加者$"#, #"^通話中$"#],
        speakingPatterns: [#"^(.+) is speaking$"#, #"^(.+) が話しています$"#, #"^Speaking$"#, #"^発言中$"#],
        indicatorClasses: ["IisKdb"],
        silentClasses: ["gjg47c"]
    )
}

public enum Meet {
    public static func extract(_ root: TreeNode, rules: MeetRules = .default) -> Reading {
        let tileRe = rules.tileButtonPatterns.map(regex)
        let speakRe = rules.speakingPatterns.map(regex)

        var participants: [String] = []
        func add(_ name: String) { if !participants.contains(name) { participants.append(name) } }

        // 1. The people panel, when it is open, lists everyone, including people off screen.
        let listRe = rules.peopleListPatterns.map(regex)
        root.forEach { n in
            guard n.role == .list, let name = n.name, matchAny(listRe, name) != nil else { return }
            for item in n.children where item.role == .listItem {
                if let s = item.name ?? item.text.split(separator: " ").first.map(String.init) { add(s) }
            }
        }

        // 2. Tiles: the largest subtree that names exactly one participant through its buttons.
        var tiles: [(name: String, node: TreeNode)] = []
        @discardableResult
        func names(_ n: TreeNode) -> Set<String> {
            var own = Set<String>()
            if n.role == .button, let label = n.name, let m = firstMatch(tileRe, label) { own.insert(m) }
            let childSets = n.children.map { names($0) }
            let all = childSets.reduce(own) { $0.union($1) }
            if all.count > 1 {
                // Children that name exactly one participant are tiles.
                for (c, s) in zip(n.children, childSets) where s.count == 1 { tiles.append((s.first!, c)) }
            }
            return all
        }
        let top = names(root)
        if top.count == 1, let only = top.first { tiles.append((only, root)) }
        for t in tiles { add(t.name) }

        // Speaking: accessibility text first, anywhere in the page, then the tile's indicator classes.
        var speaking: [String] = []
        func speak(_ name: String) { if !speaking.contains(name) { speaking.append(name) } }
        for t in tiles {
            var said = false
            t.node.forEach { n in
                for s in [n.name, n.description].compactMap({ $0 }) {
                    guard let m = matchAny(speakRe, s) else { continue }
                    speak(m.isEmpty ? t.name : m)
                    said = true
                }
            }
            if said { continue }
            t.node.forEach { n in
                let cls = Set(n.classes)
                if !cls.isDisjoint(with: rules.indicatorClasses), cls.isDisjoint(with: rules.silentClasses) { speak(t.name) }
            }
        }
        return Reading(participants: participants, speaking: speaking)
    }

    static func regex(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p) }

    /// The first capture group of the first pattern that matches.
    static func firstMatch(_ res: [NSRegularExpression], _ s: String) -> String? {
        matchAny(res, s).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// "" when a pattern without a group matches, the group when one does, nil when none match.
    static func matchAny(_ res: [NSRegularExpression], _ s: String) -> String? {
        let range = NSRange(s.startIndex..., in: s)
        for re in res {
            guard let m = re.firstMatch(in: s, range: range) else { continue }
            if m.numberOfRanges > 1, let r = Range(m.range(at: 1), in: s) { return String(s[r]) }
            return ""
        }
        return nil
    }
}
