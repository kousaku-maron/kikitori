/// Names the lines of a meeting while it is recorded, by the rules of the final pass, but without
/// voices: `SpeakerNamer` with the marks seen so far.
///
/// A mark that is still lit may turn out to have been going out already, so what is known about the
/// last moments can change. After `settling` it cannot, and a line that ended then keeps its names.
public struct LiveNames: Sendable {
    /// The longest a mark stays on after the voice.
    static let settling = max(SpeakerCue.Source.screen.afterglow, SpeakerCue.Source.ax.afterglow)
    /// Cues further away than this say nothing about a line.
    private static let reach = 3.0

    private var settled: [Double: [NamedLine]] = [:]

    private let divider: WordDivider?

    public init(divider: WordDivider? = nil) { self.divider = divider }

    /// Whether `line` has its names for good.
    public func isSettled(_ line: TimedText) -> Bool { settled[line.start] != nil }

    /// The line, cut where the speaker changes.
    /// `cues` say who spoke until `watched`, and whoever is lit then has a cue without an end.
    public mutating func lines(of line: TimedText, words: [TimedText], hasEnded: Bool, cues: [SpeakerCue], watched: Double) -> [NamedLine] {
        if let names = settled[line.start] { return names }
        let namer = SpeakerNamer(cues: cues.filter { $0.start < line.end + Self.reach && $0.end > line.start - Self.reach }, divider: divider)
        let named = namer.lines(segments: [line], words: words, stillGrows: !hasEnded)[0]
        if hasEnded, watched >= line.end + Self.settling { settled[line.start] = named }
        return named
    }
}
