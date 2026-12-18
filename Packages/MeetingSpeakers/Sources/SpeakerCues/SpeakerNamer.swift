/// Decides who said a stretch of the other track, from every cue there is.
public struct SpeakerNamer: Sendable {
    /// A marker lights up after the voice starts and goes out after it ends, so cues move earlier.
    static let lead = 0.5
    /// What a named voice counts against a marker, which knows the person directly.
    static let voiceWeight = 0.5

    /// Set when the call had one other person.
    private let only: String?
    /// Stretches with someone lit or heard.
    private let spans: [Span]

    public init(cues: [SpeakerCue]) {
        only = cues.first { $0.source == .oneOnOne }?.name
        // Accessibility and the screen look at the same page, so they count as one: two people lit
        // at once are two people, whichever of the two saw them.
        let lit = cues.filter { $0.voice == nil && $0.source != .oneOnOne }
        var heard = VoiceMatch.named(cues.filter { $0.voice != nil }, by: lit)
        for i in heard.indices { heard[i].confidence *= Self.voiceWeight }
        // A voice without a name says nothing on its own, but it makes a named one it speaks over unsure.
        let all = Span.cut(lit, earlier: Self.lead)
            + Span.cut(heard).filter { if case .voice? = $0.who { false } else { true } }
        spans = all.contains { if case .person? = $0.who { true } else { false } } ? all : []
    }

    /// Whether there is anything to go on.
    public var isEmpty: Bool { only == nil && spans.isEmpty }
    /// Whether the answer depends on the time, so word times are worth asking for.
    public var needsWordTimes: Bool { only == nil && !spans.isEmpty }

    /// How many people separated voices could be matched to: at least that many voices are on the
    /// track. Zero when separating would add nothing, or was done already.
    public static func peopleToMatch(_ cues: [SpeakerCue]) -> Int {
        guard cues.contains(where: { $0.name != nil }),
              !cues.contains(where: { $0.source == .oneOnOne || $0.voice != nil }) else { return 0 }
        return VoiceMatch.matchable(cues)
    }

    /// The person who spoke alone for most of the stretch, or nil ("相手") when nobody did, or when
    /// two were active at once for longer.
    public func name(from start: Double, to end: Double) -> String? {
        if let only { return only }
        let end = max(end, start + 0.02)  // Whisper gives some words no length
        var alone: [String: Double] = [:]
        var together = 0.0
        for span in spans where span.start < end && span.end > start {
            let overlap = (min(span.end, end) - max(span.start, start)) * span.weight
            if case .person(let name)? = span.who { alone[name, default: 0] += overlap } else { together += overlap }
        }
        guard let best = alone.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }), best.value >= together else { return nil }
        return best.key
    }
}
