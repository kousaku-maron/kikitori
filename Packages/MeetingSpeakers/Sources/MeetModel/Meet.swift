import Foundation

/// The ways a tile can say its person is speaking. Each is read separately, so a trace shows which
/// ones a source exposes and whether they agree.
public enum SpeakingSignal: String, Codable, Sendable, CaseIterable, CodingKeyRepresentable {
    /// Accessible name or description text ("<name> is speaking"). Not seen in real Meet yet.
    case accessibleText
    /// A colored frame of 2 px or more around the tile, from computed style. CDP only.
    case frame
    /// Obfuscated DOM classes on the tile's audio indicator. The last resort.
    case domClass
    /// Bars in the microphone icon of a tile without an audio indicator, from the window's pixels.
    case screen
}

/// What one look at the Meet tab says.
public struct Reading: Codable, Equatable, Sendable {
    /// Where the call was read.
    public var place: Place
    public var participants: [String]
    /// Who is speaking: from the first signal of the tree, in `SpeakingSignal.allCases` order, that
    /// names anyone, and from the screen, which is asked only about tiles the tree cannot read.
    public var speaking: [String]
    /// Who each signal says is speaking. Every signal has an entry, empty when it names nobody.
    public var bySignal: [SpeakingSignal: [String]]
    /// The local user, when the page marks one ("(You)", "(あなた)").
    public var me: String?
    /// Whether the call controls (Leave call) are on the page.
    public var inCall: Bool
    /// Each participant tile found, with its screen bounds when the source has layout. The screen
    /// analysis module uses these to name a highlighted tile.
    public var tiles: [Tile]
    /// Whether the tree can say who speaks: some tile has an audio indicator (or a signal names
    /// someone), and nobody unmuted has a tile without one. Real Meet draws the indicator around the
    /// avatar, so it is missing while that person's camera is on, and the screen has to tell.
    public var canTellSpeaking: Bool
    /// Who has a tile that does not show speech: not muted, but without an audio indicator (camera
    /// on), and without a microphone icon that was looked at.
    public var unreadable: [String]
    /// Whose tile shows a muted microphone.
    public var muted: [String]
    /// Whether the user's own microphone is off in the call, from the call's microphone button.
    public var micMuted: Bool?
    /// The page says there are people without a tile ("ほか 3 人").
    public var hasMorePeople: Bool
    /// The classes on every tile's audio indicator, or the shape of its microphone icon. They keep
    /// changing while someone speaks, so a lit tile with the same ones for long is a page that
    /// stopped updating.
    public var markers: [[String]]
    /// Who is in the call, without what only looks like a person: `participants` also has a shared
    /// screen's tile and the headings of the people panel. Empty outside a call.
    public var people: [String]
    /// The title of the calendar event. Nil outside a call and for a call without an event.
    public var title: String?
    /// Which call the page is, from its address. The small window has none.
    public var call: String?

    public init(place: Place = .page, participants: [String], speaking: [String], bySignal: [SpeakingSignal: [String]] = [:],
                me: String? = nil, inCall: Bool = false, tiles: [Tile] = [], canTellSpeaking: Bool = false,
                unreadable: [String] = [], muted: [String] = [], micMuted: Bool? = nil,
                hasMorePeople: Bool = false, markers: [[String]] = [], people: [String] = [], title: String? = nil, call: String? = nil) {
        self.place = place
        self.participants = participants
        self.speaking = speaking
        self.bySignal = bySignal
        self.me = me
        self.inCall = inCall
        self.tiles = tiles
        self.canTellSpeaking = canTellSpeaking
        self.unreadable = unreadable
        self.muted = muted
        self.micMuted = micMuted
        self.hasMorePeople = hasMorePeople
        self.markers = markers
        self.people = people
        self.title = title
        self.call = call
    }
}

public struct Tile: Codable, Equatable, Sendable {
    public var name: String
    public var bounds: Rect?

    public init(name: String, bounds: Rect?) {
        self.name = name
        self.bounds = bounds
    }
}

/// The page's own account of a fixture state, stored next to a snapshot for tests.
public struct Expected: Codable, Equatable, Sendable {
    public var participants: [String]
    public var speaking: [String]
    /// The one signal the page drew; the others must name nobody.
    public var signal: SpeakingSignal?
    public var me: String?
    public var inCall: Bool?
    public var canTellSpeaking: Bool?
}

/// The markers the rules look for. English and Japanese UI labels are both listed. The markers that
/// Vexa and Anarlog also check against real meetings come from `UpstreamMarkers`, which is generated
/// from upstream-map.json and watched daily (see README.md); the rest are kikitori's own.
public struct MeetRules: Sendable {
    /// Accessible names of buttons on a participant tile. Group 1 is the participant's name.
    public var tileButtonPatterns: [String]
    /// Accessible names of the people panel's list.
    public var peopleListPatterns: [String]
    /// Text in a people-panel row that marks the local user.
    public var selfMarkers: [String]
    /// Accessible names of the button that leaves the call.
    public var leaveCallPatterns: [String]
    /// Accessible name or description that says someone is speaking. Group 1, when present, is the name.
    public var speakingPatterns: [String]
    /// The narrowest frame that counts as the speaker highlight.
    public var minFrameWidth: Double
    /// Classes on a tile's audio indicator, and the class it carries while that person is silent.
    /// Seen in real Meet via macOS AXDOMClassList (2026-12-18): in-call tiles carry `DYfzY cYKTje`,
    /// the pre-join preview `IisKdb GF8M7d`; both show `gjg47c` while silent and level classes
    /// (`HX2H7`, `OgVli`, `wEsLMd`, `Oaajhc`, with `sxlEM`) while sound comes in.
    public var indicatorClasses: Set<String>
    public var silentClasses: Set<String>
    /// Classes that mean sound is coming in: the level classes, and the one the indicator keeps for
    /// a whole burst of speech across the gaps between syllables (real Meet: `sxlEM`, stays about
    /// 1 s after the sound stops).
    public var activeClasses: Set<String>
    /// Class on every participant tile, camera on or off (real Meet, 2026-12-18).
    public var tileClasses: Set<String> = ["oZRSLe"]
    /// Class on a tile's microphone icon while that person is muted (real Meet, 2026-12-18).
    public var mutedClasses: Set<String> = ["FTMc0c"]
    /// Class on the microphone icon at a tile's top right corner (real Meet, 2026-12-18). It is
    /// there while the person is muted or has the camera on.
    public var iconClasses: Set<String> = ["JHK7jb"]
    /// Class inside the tile of the last speaker. It stays after they stop, and comes up to 6 s late
    /// (real Meet, 2026-12-18), so it does not say who speaks now. But their icon must be there.
    public var lastSpeakerClasses: Set<String> = ["kssMZb"]
    /// Accessible names of the call's microphone button while the microphone is off, and while it
    /// is on (it names what a click does). 「マイクをオン」 was seen in real Meet (2026-12-18).
    public var micOffPatterns = [#"^Turn on microphone"#, #"^マイクをオン"#]
    public var micOnPatterns = [#"^Turn off microphone"#, #"^マイクをオフ"#]
    /// Text that stands for people without a tile. Not checked against real Meet yet.
    public var morePeoplePatterns = [#"^(?:ほか|他)\s*\d+\s*[人名]$"#, #"^\+?\d+ others?$"#, #"^\+\d+$"#]

    /// What the title of the tab starts with during a call.
    public var tabTitlePrefix = #"^Meet\s*[-–—]\s*"#
    /// What stands for a title when there is none.
    public var untitled: Set<String> = ["Meet", "Google Meet", "(No title)", "No title", "(タイトルなし)", "（タイトルなし）", "タイトルなし"]
    /// Accessible names of the part of the people panel with those who are in the call
    /// (「協力者 2」 and "Contributors 1", real Meet, 2026-12-18 and 23).
    public var inCallSectionPatterns = [#"^協力者(\s|$)"#, #"^Contributors(\s|$)"#]
    /// Names that say a tile is a shared screen.
    public var presentationPatterns = [#"プレゼンテーション"#, #"画面(を|の)?共有"#, #"(?i)\bpresentation\b"#, #"(?i)\bpresenting\b"#]
    /// Texts of Meet where a name could be.
    public var notPeople: Set<String> = ["You", "あなた", "自分", "音声を統合済み", "Merged audio"]

    public static let `default` = MeetRules(
        tileButtonPatterns: [
            #"^More options for (.+)$"#, #"^(.+) のその他の操作$"#,
            #"^Pin (.+) to your main screen\.?$"#, #"^(.+) をメイン画面に固定$"#,
        ],
        peopleListPatterns: UpstreamMarkers.Meet.peopleListPatterns,
        selfMarkers: UpstreamMarkers.Meet.selfMarkers,
        leaveCallPatterns: UpstreamMarkers.Meet.leaveCallPatterns,
        speakingPatterns: [#"^(.+) is speaking$"#, #"^(.+) が話しています$"#, #"^Speaking$"#, #"^発言中$"#],
        minFrameWidth: 2,
        indicatorClasses: ["IisKdb", "DYfzY"],
        silentClasses: Set(UpstreamMarkers.Meet.silentClasses),
        activeClasses: Set(UpstreamMarkers.Meet.activeClasses)
    )
}

public enum Meet {
    /// The microphone icons that the tree cannot speak for: on a tile, not muted.
    public static func iconsToSee(in nodes: [Node], rules: MeetRules = .default) -> [Node] {
        func has(_ node: Node, _ classes: Set<String>) -> Bool { !classes.isDisjoint(with: node.classes ?? []) }
        let icons = nodes.filter { has($0, rules.iconClasses) && !has($0, rules.mutedClasses) }
        guard !icons.isEmpty else { return [] }
        let tiles = nodes.filter { has($0, rules.tileClasses) }.map { $0.path + "." }
        return icons.filter { icon in tiles.contains { icon.path.hasPrefix($0) } }
    }

    public static func extract(_ root: TreeNode, in place: Place = .page, rules: MeetRules = .default) -> Reading {
        let tileRe = rules.tileButtonPatterns.map(regex)
        let listRe = rules.peopleListPatterns.map(regex)
        let leaveRe = rules.leaveCallPatterns.map(regex)
        let micOffRe = rules.micOffPatterns.map(regex)
        let micOnRe = rules.micOnPatterns.map(regex)
        let moreRe = rules.morePeoplePatterns.map(regex)

        var participants: [String] = []
        func add(_ name: String) { if !participants.contains(name) { participants.append(name) } }
        var me: String?
        var inCall = false
        var micButtons: Set<Bool> = []
        var hasMorePeople = false

        // The people panel, when open, lists everyone, including people without a tile on screen.
        // Each child of the list is a row: its name, or else its first text, is the person.
        root.forEach { n in
            if n.role == .button, let name = n.name {
                if matchAny(leaveRe, name) != nil { inCall = true }
                if matchAny(micOffRe, name) != nil { micButtons.insert(true) }
                if matchAny(micOnRe, name) != nil { micButtons.insert(false) }
            }
            if n.role == .text, let text = n.name, matchAny(moreRe, text) != nil { hasMorePeople = true }
            guard n.role == .list, let name = n.name, matchAny(listRe, name) != nil else { return }
            for row in n.children {
                let texts = row.texts
                guard let person = row.name ?? texts.first else { continue }
                add(person)
                if texts.contains(where: rules.selfMarkers.contains) { me = person }
            }
        }

        func has(_ n: TreeNode, _ classes: Set<String>) -> Bool { !Set(n.classes).isDisjoint(with: classes) }
        func contains(_ n: TreeNode, _ classes: Set<String>) -> Bool {
            has(n, classes) || n.children.contains { contains($0, classes) }
        }

        // Tiles: marked by their class, and named by their first text.
        var tiles: [(name: String, node: TreeNode)] = []
        if inCall {
            root.forEach { if has($0, rules.tileClasses), let name = $0.texts.first { tiles.append((name, $0)) } }
        }

        // Else the largest subtree whose buttons name exactly one participant.
        if tiles.isEmpty {
            func names(_ n: TreeNode) -> Set<String> {
                var own = Set<String>()
                if n.role == .button, let label = n.name, let m = firstMatch(tileRe, label) { own.insert(m) }
                let childSets = n.children.map(names)
                let all = childSets.reduce(own) { $0.union($1) }
                if all.count > 1 {
                    for (c, s) in zip(n.children, childSets) where s.count == 1 { tiles.append((s.first!, c)) }
                }
                return all
            }
            let top = names(root)
            if top.count == 1, let only = top.first { tiles.append((only, root)) }
        }

        // Else the largest subtree holding exactly one audio indicator. The people panel has one on
        // the local user's row, which is not a tile.
        if tiles.isEmpty, inCall {
            func count(_ n: TreeNode) -> Int {
                if n.role == .list, let name = n.name, matchAny(listRe, name) != nil { return 0 }
                let counts = n.children.map(count)
                let total = counts.reduce(has(n, rules.indicatorClasses) ? 1 : 0, +)
                if total > 1 {
                    for (c, k) in zip(n.children, counts) where k == 1 {
                        if let name = c.texts.first { tiles.append((name, c)) }
                    }
                }
                return total
            }
            _ = count(root)
        }
        for t in tiles { add(t.name) }

        var bySignal: [SpeakingSignal: [String]] = [:]
        for signal in SpeakingSignal.allCases {
            var who: [String] = []
            for t in tiles {
                for name in speakers(signal, tile: t.node, tileName: t.name, rules: rules) where !who.contains(name) {
                    who.append(name)
                }
            }
            bySignal[signal] = who
        }
        let inTree = SpeakingSignal.allCases.lazy.filter { $0 != .screen }.compactMap { bySignal[$0] }.first { !$0.isEmpty } ?? []
        let speaking = inTree + (bySignal[.screen] ?? []).filter { !inTree.contains($0) }
        func sawIcon(_ tile: TreeNode) -> Bool {
            var icons: [MicIcon] = []
            tile.forEach { if let icon = $0.icon { icons.append(icon) } }
            // On the last speaker's tile, something covers an icon that cannot be seen.
            return !icons.isEmpty && !(icons.contains(.notDrawn) && contains(tile, rules.lastSpeakerClasses))
        }
        // A silent indicator is readable too. An unmuted tile without one may be talking unseen.
        let readable = tiles.filter { contains($0.node, rules.indicatorClasses) || sawIcon($0.node) }
        let unreadable = tiles.filter {
            has($0.node, rules.tileClasses) && !contains($0.node, rules.indicatorClasses)
                && !contains($0.node, rules.mutedClasses) && !sawIcon($0.node)
        }
        let markers = tiles.map { tile in
            var classes: [String] = []
            tile.node.forEach { if has($0, rules.indicatorClasses) { classes += $0.classes.sorted() } }
            tile.node.forEach { if let icon = $0.icon { classes.append("\(icon)") } }
            return classes
        }
        return Reading(place: place, participants: participants, speaking: speaking, bySignal: bySignal, me: me, inCall: inCall,
                       tiles: tiles.map { Tile(name: $0.name, bounds: $0.node.bounds) },
                       canTellSpeaking: unreadable.isEmpty && (!readable.isEmpty || !speaking.isEmpty),
                       unreadable: unreadable.map(\.name),
                       muted: tiles.filter { contains($0.node, rules.mutedClasses) }.map(\.name),
                       micMuted: micButtons.count == 1 ? micButtons.first : nil, hasMorePeople: hasMorePeople, markers: markers,
                       people: inCall ? people(in: root, tiles: tiles, rules: rules) : [],
                       title: inCall && place == .page ? title(in: root, rules: rules) : nil)
    }

    /// Who one signal says is speaking inside one tile.
    static func speakers(_ signal: SpeakingSignal, tile: TreeNode, tileName: String, rules: MeetRules) -> [String] {
        var found = false
        var named: [String] = []
        switch signal {
        case .accessibleText:
            let re = rules.speakingPatterns.map(regex)
            tile.forEach { n in
                for s in [n.name, n.description].compactMap({ $0 }) {
                    guard let m = matchAny(re, s) else { continue }
                    if m.isEmpty { found = true } else { named.append(m) }
                }
            }
        case .frame:
            tile.forEach { n in
                if let f = n.frame, f.colored, f.width >= rules.minFrameWidth { found = true }
            }
        case .domClass:
            tile.forEach { n in
                let cls = Set(n.classes)
                guard !cls.isDisjoint(with: rules.indicatorClasses) else { return }
                if cls.isDisjoint(with: rules.silentClasses) || !cls.isDisjoint(with: rules.activeClasses) { found = true }
            }
        case .screen:
            // Where the tree has an indicator, the tree decides.
            var hasIndicator = false
            tile.forEach { n in
                if !Set(n.classes).isDisjoint(with: rules.indicatorClasses) { hasIndicator = true }
                if n.icon?.hasSound == true { found = true }
            }
            if hasIndicator { found = false }
        }
        return named + (found ? [tileName] : [])
    }

    static func regex(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p) }

    /// The first capture group of the first pattern that matches, when it has one.
    static func firstMatch(_ res: [NSRegularExpression], _ s: String) -> String? {
        matchAny(res, s).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// The capture group when a pattern with a group matches, "" when one without a group matches,
    /// nil when none match.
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
