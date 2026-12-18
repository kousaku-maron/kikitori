/// Finds out whose voice each separated voice is: the person who was lit alone for most of the
/// time that voice spoke alone. The voice then carries the name to where the page was not seen.
enum VoiceMatch {
    /// The leader's share of the time both a voice and a person were clear, and the least such
    /// time. Anarlog uses 0.6 and 2 s. In real meetings (docs/voice-separation.md) a voice of one
    /// person reached 0.8 or more, and 0.6 let a voice that was really two people through.
    static let minShare = 0.75
    static let minOverlap = 2.0
    /// Pauses of one voice up to this long belong to it when no other voice speaks in them, so
    /// that a word there does not fall out of the line.
    static let longestPause = 1.0

    /// How many people were lit alone long enough for a voice to be matched to them.
    static func matchable(_ lit: [SpeakerCue]) -> Int {
        var alone: [SpeakerCue.Who: Double] = [:]
        for span in Span.cut(lit) { if let who = span.who { alone[who, default: 0] += span.end - span.start } }
        return alone.values.filter { $0 >= minOverlap }.count
    }

    /// The same cues with names instead of voices. A voice nobody can be matched to stays a voice.
    static func named(_ voices: [SpeakerCue], by lit: [SpeakerCue]) -> [SpeakerCue] {
        let people = Span.cut(lit, earlier: SpeakerNamer.lead)
        var votes: [String: [SpeakerCue.Who: Double]] = [:]
        for span in Span.cut(voices) {
            guard case .voice(let voice)? = span.who else { continue }
            for other in people where other.start < span.end && other.end > span.start {
                guard let who = other.who else { continue }
                votes[voice, default: [:]][who, default: 0] += min(other.end, span.end) - max(other.start, span.start)
            }
        }
        let names = votes.compactMapValues { tally -> SpeakerCue.Who? in
            let total = tally.values.reduce(0, +)
            guard total >= minOverlap, let leader = tally.max(by: { $0.value < $1.value }) else { return nil }
            return leader.value >= minShare * total ? leader.key : nil
        }
        return withoutPauses(voices).map { cue in
            var cue = cue
            if let who = cue.voice.flatMap({ names[$0] }) { cue.who = who }
            return cue
        }
    }

    private static func withoutPauses(_ cues: [SpeakerCue]) -> [SpeakerCue] {
        var result: [SpeakerCue] = []
        var latest = 0.0
        for cue in cues.sorted(by: { $0.start < $1.start }) {
            if let last = result.last, last.who == cue.who, last.end == latest, cue.start - last.end <= longestPause {
                result[result.count - 1].end = max(last.end, cue.end)
            } else {
                result.append(cue)
            }
            latest = max(latest, cue.end)
        }
        return result
    }
}

/// A stretch in which the same people, or voices, were active.
struct Span: Sendable {
    var start: Double
    var end: Double
    /// Nil while two or more are active at once.
    var who: SpeakerCue.Who?
    var weight: Double

    /// Cuts one source's cues at every change. Times move `earlier` by that many seconds.
    static func cut(_ cues: [SpeakerCue], earlier lead: Double = 0) -> [Span] {
        let edges = cues.flatMap { [($0.start, true, $0), ($0.end, false, $0)] }
            .sorted { ($0.0, $0.1 ? 1 : 0) < ($1.0, $1.1 ? 1 : 0) }
        var active: [SpeakerCue.Who: (count: Int, confidence: Double)] = [:]
        var result: [Span] = []
        var from = 0.0
        for (time, starts, cue) in edges {
            if time > from, !active.isEmpty {
                result.append(Span(start: from - lead, end: time - lead, who: active.count == 1 ? active.first!.key : nil,
                                   weight: active.values.map(\.confidence).max()!))
            }
            from = time
            let count = (active[cue.who]?.count ?? 0) + (starts ? 1 : -1)
            active[cue.who] = count > 0 ? (count, max(cue.confidence, active[cue.who]?.confidence ?? 0)) : nil
        }
        return result
    }
}
