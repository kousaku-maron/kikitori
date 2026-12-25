/// Decides who said a stretch of the other track, from every cue there is.
public struct SpeakerNamer: Sendable {
    /// What a named voice counts against a marker, which knows the person directly.
    static let voiceWeight = 0.5

    /// Set when the call had one other person.
    private let only: String?
    /// Stretches with someone lit or heard.
    private let spans: [Span]
    /// The same, with the voice choosing between people lit at once.
    private let settled: [Span]
    /// The marks, and the voices that are clearly one person's, for `canBe`.
    private let marks: [Stretch]
    private let clearVoices: [Span]
    /// nil when each word may be somebody else's, as in English.
    let divider: WordDivider?

    /// With a `divider`, `lines` gives a whole phrase to one person.
    public init(cues: [SpeakerCue], divider: WordDivider? = nil) {
        self.divider = divider
        only = cues.first { $0.source == .oneOnOne }?.name
        // Accessibility and the screen look at the same page, so they count as one: two people lit
        // at once are two people, whichever of the two saw them.
        let lit = cues.filter { $0.voice == nil && $0.source != .oneOnOne }
        let separated = cues.filter { $0.voice != nil }
        var heard = VoiceMatch.named(separated, by: lit)
        for i in heard.indices { heard[i].confidence *= Self.voiceWeight }
        marks = lit.flatMap(Stretch.lit)
        let seen = Span.cut(marks), voices = Span.cut(heard.map(Stretch.heard))
        // A voice without a name says nothing on its own, but it makes a named one it speaks over unsure.
        let named = voices.filter { if case .voice? = $0.who { false } else { true } }
        let knowsSomeone = (seen + named).contains { if case .person? = $0.who { true } else { false } }
        spans = knowsSomeone ? seen + named : []
        let clear = Span.cut(VoiceMatch.named(separated, by: lit, share: VoiceMatch.clearShare).map(Stretch.heard))
        clearVoices = clear
        settled = knowsSomeone ? seen.flatMap { $0.settled(by: clear) } + named : []
    }

    /// Whether there is anything to go on.
    public var isEmpty: Bool { only == nil && spans.isEmpty }

    /// How many people separated voices could be matched to: at least that many voices are on the
    /// track. Zero when separating would add nothing, or was done already.
    public static func peopleToMatch(_ cues: [SpeakerCue]) -> Int {
        guard cues.contains(where: { $0.name != nil }),
              !cues.contains(where: { $0.source == .oneOnOne || $0.voice != nil }) else { return 0 }
        return VoiceMatch.matchable(cues)
    }

    /// The person who spoke alone for most of the stretch, or nil ("相手") when nobody did, or when
    /// two were active at once for longer.
    public func name(from start: Double, to end: Double) -> String? { name(from: start, to: end, in: spans) }

    /// The same, but while two or more are lit, the one of them whose voice it is. On its own it is
    /// wrong too often: a short "yes" over someone else's voice gets the other's name
    /// (docs/voice-separation.md). So it needs that person's own words next to it.
    func likelyName(from start: Double, to end: Double) -> String? { name(from: start, to: end, in: settled) }

    /// Whether neither the marks nor the voices say that somebody other than `name` spoke. A mark that
    /// is going out counts only while no other is lit, and a voice without a name says nothing. Pass
    /// false for `marks` to ask the voices alone.
    func canBe(_ name: String, from start: Double, to end: Double, marks asksMarks: Bool = true) -> Bool {
        let who = SpeakerCue.Who.person(name)
        if asksMarks {
            let sure = lit(from: start, to: end)
            let lit = sure.isEmpty ? Self.there(marks.lazy.map { ($0.start, $0.end, $0.who) }, from: start, to: end) : sure
            guard lit.isEmpty || lit.contains(who) else { return false }
        }
        let heard = Self.there(clearVoices.lazy.flatMap { span in span.active.map { (span.start, span.end, $0) } }, from: start, to: end)
        return heard.isEmpty || heard.contains(who)
    }

    /// Everybody whose mark is on, and not only going out.
    func lit(from start: Double, to end: Double) -> Set<SpeakerCue.Who> {
        Self.there(marks.lazy.filter { !$0.isFading }.map { ($0.start, $0.end, $0.who) }, from: start, to: end)
    }

    private static func there(_ all: some Sequence<(start: Double, end: Double, who: SpeakerCue.Who)>,
                              from start: Double, to end: Double) -> Set<SpeakerCue.Who> {
        let shortest = 0.1  // less is the edge of a neighbour's
        var times: [SpeakerCue.Who: Double] = [:]
        for one in all where one.start < end && one.end > start {
            if case .voice = one.who { continue }
            times[one.who, default: 0] += min(one.end, end) - max(one.start, start)
        }
        return Set(times.filter { $0.value >= shortest }.keys)
    }

    private func name(from start: Double, to end: Double, in spans: [Span]) -> String? {
        if let only { return only }
        let end = max(end, start + 0.02)  // a word may have no length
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
