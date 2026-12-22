import MeetModel

/// Turns readings of the Meet page, taken a few times a second, into cues. A reading is nil when
/// the page cannot be believed at that moment (hidden, minimized, behind another tab, or gone).
public struct CueTracker {
    /// Chromium stops updating the tree of a page nobody can see, and a lit tile then stays lit.
    /// While someone really speaks, the marker's level classes change at least every 1.2 s (two
    /// test calls, 99 stretches), so one that has not changed for this long is a frozen page.
    static let frozenAfter = 2.0
    /// Readings further apart than this leave a hole instead of one long cue.
    static let longestGap = 1.0
    /// Readings (0.2 s apart) before a person counts as having been in the call.
    static let presentAfter = 5

    /// The bars in a microphone icon shrink to dots between words. The tree's marker stays on across
    /// them, for 0.6 to 1.4 s, so what the screen says is held for as long to mean the same.
    static let holdsBars = 1.2

    private var open: [String: (start: Double, source: SpeakerCue.Source)] = [:]
    /// When each person's microphone icon last showed bars.
    private var bars: [String: Double] = [:]
    private var last: Double?
    private var markers: (state: [[String]], since: Double) = ([], 0)
    /// Where the call was seen at the last look. The first reading of a place that was out of sight
    /// may still be the old one.
    private var place: Place?
    private var seen: [String: Int] = [:]
    private var sawMoreThanTwo = false
    /// Readings of the page itself that showed tiles.
    private var pageLooks = 0
    private var finder: SelfFinder

    /// `knownSelf` is the user's name in Meet from an earlier call, if one was learned.
    public init(knownSelf: String? = nil) { finder = SelfFinder(known: knownSelf) }

    /// The user's own name in this call, when something in it gave that away.
    public var learnedSelf: String? { finder.learned }

    /// Which of `people` is the user, when that is known.
    public func me(among people: [String]) -> String? { finder.name(among: people) }

    /// Takes one reading at `time` (seconds from the start) and returns the cues that ended.
    public mutating func look(_ reading: Reading?, at time: Double) -> [SpeakerCue] {
        var closed: [SpeakerCue] = []
        if let last, time - last > Self.longestGap { closed += close(open.keys, at: last) }
        guard let reading, reading.inCall else {
            closed += close(open.keys, at: last ?? time)
            (last, place, bars) = (time, nil, [:])
            return closed
        }
        defer { (last, place) = (time, reading.place) }
        guard reading.place == place else {
            bars = [:]
            return closed + close(open.keys, at: last ?? time)
        }

        for name in reading.participants { seen[name, default: 0] += 1 }
        if reading.place == .page, !reading.tiles.isEmpty { pageLooks += 1 }
        if reading.tiles.count > 2 || reading.hasMorePeople { sawMoreThanTwo = true }
        finder.look(reading)

        if markers.state != reading.markers { markers = (reading.markers, time) }
        if !open.isEmpty, time - markers.since > Self.frozenAfter { return closed + close(open.keys, at: markers.since) }

        // Someone who may be talking unseen makes every other answer a guess. The user is not on
        // the other track, so their own camera does not matter.
        let me = finder.name(among: reading.participants)
        let blind = reading.unreadable.contains { $0 != me }
        let frozen = time - markers.since > Self.frozenAfter
        let onScreen = reading.bySignal[.screen] ?? []
        for name in onScreen { bars[name] = time }
        var lit = bars.filter { time - $0.value < Self.holdsBars }.mapValues { _ in SpeakerCue.Source.screen }
        // Where the tree can tell, it decides.
        for name in reading.speaking where !onScreen.contains(name) { lit[name] = .ax }
        if blind || frozen { lit = [:] }
        closed += close(open.filter { lit[$0.key] != $0.value.source }.keys, at: time)
        for (name, source) in lit where open[name] == nil { open[name] = (time, source) }
        return closed
    }

    /// Ends the recording: the cues still open.
    public mutating func finish() -> [SpeakerCue] { close(open.keys, at: last ?? 0) }

    /// The final list for a finished recording: without the user, who is never on the other track,
    /// and with one cue over everything when the call had exactly one other person.
    public func settle(_ cues: [SpeakerCue], duration: Double) -> [SpeakerCue] {
        let present = Set(seen.filter { $0.value >= Self.presentAfter }.keys)
        guard let me = finder.name(among: present) else { return cues.sorted { $0.start < $1.start } }
        var result = cues.filter { $0.name != me }.sorted { $0.start < $1.start }
        let others = present.subtracting([me])
        // The small window may leave people out, so it alone does not show that there are only two.
        if !sawMoreThanTwo, pageLooks >= Self.presentAfter, others.count == 1, let other = others.first, duration > 0 {
            result.insert(SpeakerCue(start: 0, end: duration, who: .person(other), source: .oneOnOne), at: 0)
        }
        return result
    }

    private mutating func close(_ names: some Sequence<String>, at end: Double) -> [SpeakerCue] {
        Array(names).sorted().compactMap { name in
            guard let (start, source) = open.removeValue(forKey: name), end > start else { return nil }
            return SpeakerCue(start: start, end: end, who: .person(name), source: source)
        }
    }
}

/// Works out which participant is the user. Meet says so only in the people panel ("（あなた）").
/// Otherwise, the user is the one whose tile shows muted and unmuted in step with the call's own
/// microphone button while it changes, when nobody else's does.
struct SelfFinder {
    /// Readings a tile may disagree with the button before it is someone else (they do not change
    /// in the same instant).
    static let patience = 5

    private var known: String?
    private var panel: String?
    private var disagreed: [String: Int] = [:]
    private var others: Set<String> = []
    /// For each person, the button states their tile has matched.
    private var matched: [String: Set<Bool>] = [:]

    init(known: String?) { self.known = known }

    mutating func look(_ reading: Reading) {
        if let me = reading.me { panel = me }
        guard let muted = reading.micMuted else { return }
        for name in Set(reading.tiles.map(\.name)) {
            if reading.muted.contains(name) == muted {
                disagreed[name] = 0
                matched[name, default: []].insert(muted)
            } else {
                disagreed[name, default: 0] += 1
                if disagreed[name]! >= Self.patience { others.insert(name) }
            }
        }
    }

    var learned: String? {
        if let panel { return panel }
        let inStep = matched.filter { $0.value.count == 2 && !others.contains($0.key) }.keys
        return inStep.count == 1 && matched.keys.allSatisfy { $0 == inStep.first || others.contains($0) } ? inStep.first : nil
    }

    func name(among people: some Collection<String>) -> String? {
        let name = learned ?? known.flatMap { others.contains($0) ? nil : $0 }
        return name.flatMap { people.contains($0) ? $0 : nil }
    }
}
