/// Finds out whose voice each separated voice is: the person who was lit alone for most of the
/// time that voice spoke alone. The voice then carries the name to where the page was not seen.
enum VoiceMatch {
    /// The leader's share of the time both a voice and a person were clear, and the least such
    /// time. Anarlog uses 0.6 and 2 s. In the public AMI meetings (docs/voice-separation.md) a voice of
    /// one person reached 0.8 or more, and 0.6 let a voice that was really two people through.
    static let minShare = 0.75
    static let minOverlap = 2.0
    /// The share it takes to choose between people lit at once. It is above `minShare` so that one
    /// voice made of two people does not choose, while a voice of one person still does.
    static let clearShare = 0.85
    /// Pauses of one voice up to this long belong to it when no other voice speaks in them, so
    /// that a word there does not fall out of the line.
    static let longestPause = 1.0

    /// How many people were lit alone long enough for a voice to be matched to them.
    static func matchable(_ lit: [SpeakerCue]) -> Int {
        var alone: [SpeakerCue.Who: Double] = [:]
        for span in Span.cut(lit.flatMap(Stretch.lit)) {
            if let who = span.who { alone[who, default: 0] += span.end - span.start }
        }
        return alone.values.filter { $0 >= minOverlap }.count
    }

    /// The same cues with names instead of voices. A voice nobody can be matched to stays a voice.
    static func named(_ voices: [SpeakerCue], by lit: [SpeakerCue], share minShare: Double = minShare) -> [SpeakerCue] {
        let people = Span.cut(lit.flatMap(Stretch.lit))
        var votes: [String: [SpeakerCue.Who: Double]] = [:]
        for span in Span.cut(voices.map(Stretch.heard)) {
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

/// When one person or voice was active, on the clock of the audio.
struct Stretch: Sendable {
    /// A mark lights up after the voice starts, so what it says moves earlier.
    static let lead = 0.5

    var start: Double
    var end: Double
    var who: SpeakerCue.Who
    var confidence: Double
    /// The voice may be over already.
    var isFading = false

    static func heard(_ voice: SpeakerCue) -> Stretch {
        Stretch(start: voice.start, end: voice.end, who: voice.who, confidence: voice.confidence)
    }

    /// The mark of a tile: sure while the voice was there, and fading for as long as it stays on after.
    static func lit(_ mark: SpeakerCue) -> [Stretch] {
        let start = mark.start - lead, end = mark.end - lead
        let voiceEnd = min(max(mark.end - mark.source.afterglow, start), end)
        return [
            Stretch(start: start, end: voiceEnd, who: mark.who, confidence: mark.confidence),
            Stretch(start: voiceEnd, end: end, who: mark.who, confidence: mark.confidence, isFading: true),
        ].filter { $0.end > $0.start }
    }
}

extension SpeakerCue.Source {
    /// How long the mark stays on after the voice ends.
    var afterglow: Double {
        // Meet keeps its own marker on for 0.6 to 1.4 s (experiments/meet-speaker/README.md).
        self == .screen ? CueTracker.holdsBars : 1.0
    }
}

/// A stretch in which the same people, or voices, were active.
struct Span: Sendable {
    var start: Double
    var end: Double
    var active: Set<SpeakerCue.Who>
    var weight: Double
    var length: Double { end - start }
    /// Nil while two or more are active at once.
    var who: SpeakerCue.Who? { active.count == 1 ? active.first : nil }

    /// Cuts out the parts in which the one voice heard belongs to one of the people lit at once.
    func settled(by voices: [Span]) -> [Span] {
        guard active.count > 1 else { return [self] }
        var result: [Span] = []
        var rest = self
        for voice in voices where voice.start < end && voice.end > start {
            guard let who = voice.who, active.contains(who) else { continue }
            let from = max(voice.start, start), to = min(voice.end, end)
            if from > rest.start { result.append(Span(start: rest.start, end: from, active: active, weight: weight)) }
            result.append(Span(start: from, end: to, active: [who], weight: weight))
            rest.start = to
        }
        return rest.end > rest.start ? result + [rest] : result
    }

    /// Cuts the stretches of one source at every change. Whoever is only fading counts while nobody
    /// is sure, so the mark left by the last speaker does not hide the next one.
    static func cut(_ stretches: [Stretch]) -> [Span] {
        let edges = stretches.flatMap { [($0.start, true, $0), ($0.end, false, $0)] }
            .sorted { ($0.0, $0.1 ? 1 : 0) < ($1.0, $1.1 ? 1 : 0) }
        var active: [SpeakerCue.Who: (sure: Int, fading: Int, confidence: Double)] = [:]
        var result: [Span] = []
        var from = 0.0
        for (time, starts, stretch) in edges {
            if time > from, !active.isEmpty {
                let sure = active.filter { $0.value.sure > 0 }
                let speaking = sure.isEmpty ? active : sure
                result.append(Span(start: from, end: time, active: Set(speaking.keys),
                                   weight: speaking.values.map(\.confidence).max()!))
            }
            from = time
            var now = active[stretch.who] ?? (0, 0, 0)
            if stretch.isFading { now.fading += starts ? 1 : -1 } else { now.sure += starts ? 1 : -1 }
            now.confidence = max(now.confidence, stretch.confidence)
            active[stretch.who] = now.sure + now.fading > 0 ? now : nil
        }
        return result
    }
}
