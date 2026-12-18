/// Decides who said a stretch of the other track, from every cue there is.
public struct SpeakerNamer: Sendable {
    /// A marker lights up after the voice starts and goes out after it ends, so cues move earlier.
    static let lead = 0.5

    private struct Span { var start: Double; var end: Double; var name: String?; var weight: Double }

    /// Set when the call had one other person.
    private let only: String?
    /// Stretches with someone lit, by source. The name is nil while two or more are lit at once.
    private let spans: [Span]

    public init(cues: [SpeakerCue]) {
        only = cues.first { $0.source == .oneOnOne }?.name
        // Voices without a name wait for the step that matches them to people.
        let named = cues.filter { $0.name != nil && $0.source != .oneOnOne }
        spans = Dictionary(grouping: named, by: \.source).values.flatMap(Self.spans)
    }

    /// Whether there is anything to go on.
    public var isEmpty: Bool { only == nil && spans.isEmpty }
    /// Whether the answer depends on the time, so word times are worth asking for.
    public var needsWordTimes: Bool { only == nil && !spans.isEmpty }

    /// The person lit alone for most of the stretch, or nil ("相手") when nobody was, or when two
    /// were lit at once for longer.
    public func name(from start: Double, to end: Double) -> String? {
        if let only { return only }
        let end = max(end, start + 0.02)  // Whisper gives some words no length
        var alone: [String: Double] = [:]
        var together = 0.0
        for span in spans where span.start < end && span.end > start {
            let overlap = (min(span.end, end) - max(span.start, start)) * span.weight
            if let name = span.name { alone[name, default: 0] += overlap } else { together += overlap }
        }
        guard let best = alone.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }), best.value >= together else { return nil }
        return best.key
    }

    /// Cuts one source's cues at every change, keeping the name only where one person is lit.
    private static func spans(_ cues: [SpeakerCue]) -> [Span] {
        let edges = cues.flatMap { [($0.start, true, $0), ($0.end, false, $0)] }
            .sorted { ($0.0, $0.1 ? 1 : 0) < ($1.0, $1.1 ? 1 : 0) }
        var lit: [String: (count: Int, confidence: Double)] = [:]
        var result: [Span] = []
        var from = 0.0
        for (time, starts, cue) in edges {
            guard let name = cue.name else { continue }
            if time > from, !lit.isEmpty {
                result.append(Span(start: from - lead, end: time - lead, name: lit.count == 1 ? lit.first!.key : nil,
                                   weight: lit.values.map(\.confidence).max()!))
            }
            from = time
            let count = (lit[name]?.count ?? 0) + (starts ? 1 : -1)
            lit[name] = count > 0 ? (count, max(cue.confidence, lit[name]?.confidence ?? 0)) : nil
        }
        return result
    }
}
