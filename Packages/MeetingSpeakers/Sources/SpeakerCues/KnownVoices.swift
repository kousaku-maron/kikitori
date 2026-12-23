/// How the people on the page sound, learned from when only their mark was on. It tells whether a
/// stretch of the track sounds like one of them. The limits come from the public AMI meetings
/// (docs/voice-separation.md).
public struct KnownVoices {
    /// The voiceprint of a stretch of the track, at unit length. nil when it is too short to have one.
    public typealias Print = (_ start: Double, _ end: Double) -> [Float]?

    private let people: [SpeakerCue.Who: [Float]]
    private let print: Print

    /// Knows nobody in a call with one other person, whose voice is every voice.
    public init(cues: [SpeakerCue], print: @escaping Print) {
        self.print = print
        let isOneOnOne = cues.contains { $0.source == .oneOnOne }
        let sure = isOneOnOne ? [] : cues.filter { $0.voice == nil }.flatMap(Stretch.lit).filter { !$0.isFading }
        var alone: [SpeakerCue.Who: [Span]] = [:]
        for span in Span.cut(sure) where span.length >= Self.shortestSample {
            if let who = span.who { alone[who, default: []].append(span) }
        }
        people = alone.compactMapValues { spans in
            Self.typical(spans.sorted { $0.length > $1.length }.prefix(Self.mostSamples).compactMap {
                print($0.start, min($0.end, $0.start + Self.longestSample))
            })
        }
    }

    /// What the voice of a stretch says.
    func opinion(from start: Double, to end: Double) -> VoiceOpinion {
        guard !people.isEmpty, let heard = print(start, end) else { return VoiceOpinion(likeness: [:], length: end - start) }
        return VoiceOpinion(likeness: people.mapValues { Self.likeness($0, heard) }, length: end - start)
    }

    private static let shortestSample = 1.5
    private static let longestSample = 8.0
    private static let mostSamples = 24
    private static let fewestSamples = 3
    /// Less than this is another person, who spoke while the mark was on, or noise.
    private static let sameVoice = 0.35

    /// The mean of the samples that are alike. nil when there are too few.
    private static func typical(_ samples: [[Float]]) -> [Float]? {
        var kept = samples
        for _ in 0..<3 {
            guard kept.count >= fewestSamples else { return nil }
            let mean = mean(kept)
            kept = samples.filter { likeness($0, mean) >= sameVoice }
        }
        return kept.count >= fewestSamples ? mean(kept) : nil
    }

    private static func mean(_ prints: [[Float]]) -> [Float] {
        var sum = [Float](repeating: 0, count: prints[0].count)
        for print in prints { for i in sum.indices { sum[i] += print[i] } }
        let length = likeness(sum, sum).squareRoot()
        return length > 0 ? sum.map { $0 / Float(length) } : sum
    }

    /// The cosine of two voiceprints: about 0 for two people, and 0.5 or more for the same one.
    private static func likeness(_ a: [Float], _ b: [Float]) -> Double { Double(zip(a, b).reduce(0) { $0 + $1.0 * $1.1 }) }
}

/// How much one stretch sounds like each person.
struct VoiceOpinion {
    var likeness: [SpeakerCue.Who: Double]
    var length: Double

    /// Whether it is clearly not the voice of `name`: another person's fits, or theirs does not at all.
    /// The end of a sentence is often too weak to sound like anybody, so where their mark is on, `isLit`,
    /// it takes longer to say the latter. A wrong yes costs a name, so this takes less than to give one.
    func rulesOut(_ name: String, isLit: Bool) -> Bool {
        guard let own = likeness[.person(name)] else { return false }
        return (own < 0.2 && length >= (isLit ? 1.5 : 0.4))
            || likeness.contains { $0.key != .person(name) && $0.value >= 0.3 && leads($0.key, by: 0.1) }
    }

    /// The person whose voice it clearly is. `lit` are those whose mark is on, and nobody else can
    /// be meant. Without any, only the voice says who, so it takes a little more.
    func speaker(among lit: Set<SpeakerCue.Who>) -> String? {
        guard let (who, value) = likeness.max(by: { $0.value < $1.value }), case .person(let name) = who else { return nil }
        guard lit.isEmpty ? value >= 0.5 : value >= 0.45 && lit.contains(who), leads(who, by: 0.15) else { return nil }
        return name
    }

    private func leads(_ who: SpeakerCue.Who, by margin: Double) -> Bool {
        likeness.allSatisfy { $0.key == who || $0.value + margin <= likeness[who]! }
    }
}
