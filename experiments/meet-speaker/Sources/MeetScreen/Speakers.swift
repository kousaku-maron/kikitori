import MeetModel

/// Where a speaker verdict came from.
public enum SourceKind: String, Codable, Sendable, CaseIterable {
    /// The accessibility tree (macOS AX, or CDP in tests).
    case accessibility
    /// Screen analysis: a highlighted tile in captured frames.
    case screen
}

/// The name a moment of audio is bound to.
public enum BoundSpeaker: Equatable, Sendable {
    case named(String)
    /// Nobody lit, or two or more lit at once. Overlap is ambiguous, so no name is guessed.
    case unknown

    /// A name only when exactly one tile is lit. The idea comes from Vexa's `pickBoundName`
    /// (github.com/Vexa-ai/vexa, core/meetings/modules/gmeet-capture, Apache-2.0); this is our own
    /// implementation, not a copy of its code.
    public static func bind(lit: [String]) -> BoundSpeaker {
        lit.count == 1 ? .named(lit[0]) : .unknown
    }
}

/// One source's answer for one moment.
public struct SpeakerVerdict: Equatable, Sendable {
    public var source: SourceKind
    public var participants: [String]
    public var speaking: [String]

    public init(source: SourceKind, participants: [String], speaking: [String]) {
        self.source = source
        self.participants = participants
        self.speaking = speaking
    }

    /// The speaker to put on this moment's audio.
    public var bound: BoundSpeaker { .bind(lit: speaking) }
}

/// A way to tell who is speaking. Returns nil when it cannot tell right now (no Meet tab, no
/// speaking marker in the tree, no frame captured), so the next source gets a turn.
public protocol SpeakerSource {
    var kind: SourceKind { get }
    func verdict() -> SpeakerVerdict?
}

/// The owner's settings. Screen analysis is off unless the owner turns it on in the app settings.
public struct SpeakerSettings: Equatable, Sendable {
    public var screenAnalysis: Bool
    /// The order sources are asked in.
    public var order: [SourceKind]

    public static let `default` = SpeakerSettings(screenAnalysis: false, order: [.accessibility, .screen])

    public init(screenAnalysis: Bool, order: [SourceKind]) {
        self.screenAnalysis = screenAnalysis
        self.order = order
    }

    func allows(_ kind: SourceKind) -> Bool {
        switch kind {
        case .accessibility: true
        case .screen: screenAnalysis
        }
    }
}

/// What the recorder writes for one moment.
public enum Attribution: Equatable, Sendable {
    /// A source could tell. Its `bound` is a name only when exactly one person is lit.
    case named(SpeakerVerdict)
    /// No enabled source could tell. The transcript keeps today's me/other split.
    case meOrOther

    /// The name for this moment, or nil (unknown, or me/other). The other track still says "other".
    public var name: String? {
        guard case .named(let v) = self, case .named(let n) = v.bound else { return nil }
        return n
    }
}

/// Asks the enabled sources in the configured order and takes the first verdict.
public struct SpeakerPipeline {
    public let settings: SpeakerSettings
    private let sources: [SourceKind: SpeakerSource]

    public init(settings: SpeakerSettings, sources: [SpeakerSource]) {
        self.settings = settings
        self.sources = Dictionary(sources.map { ($0.kind, $0) }, uniquingKeysWith: { a, _ in a })
    }

    /// The sources that will be asked, in order. A disabled source is never asked, so screen
    /// capture does not start while screen analysis is off.
    public var active: [SourceKind] { settings.order.filter { settings.allows($0) && sources[$0] != nil } }

    public func attribute() -> Attribution {
        for kind in active {
            if let v = sources[kind]?.verdict() { return .named(v) }
        }
        return .meOrOther
    }
}

/// The accessibility source: reads the tree, runs the Meet rules, and answers only when the tree
/// carries a speaking marker.
public struct AXSpeakerSource: SpeakerSource {
    public let kind = SourceKind.accessibility
    private let readTree: () -> TreeNode?
    private let rules: MeetRules

    public init(rules: MeetRules = .default, readTree: @escaping () -> TreeNode?) {
        self.readTree = readTree
        self.rules = rules
    }

    public func verdict() -> SpeakerVerdict? {
        guard let tree = readTree() else { return nil }
        let r = Meet.extract(tree, rules: rules)
        guard r.canTellSpeaking else { return nil }
        return SpeakerVerdict(source: .accessibility, participants: r.participants, speaking: r.speaking)
    }
}
