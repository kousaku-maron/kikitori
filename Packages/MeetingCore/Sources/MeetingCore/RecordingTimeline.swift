/// Where a recording is in time, whichever devices bring the sound: every second of the meeting gets
/// a second of the tracks, so that text, muting, and names keep their place. Times are seconds of one
/// clock that never jumps.
public struct RecordingTimeline {
    /// Sound that comes this much after the end of the last is the next one, not a gap.
    static let jitter = 0.05
    /// How late sound may still come before silence takes its place.
    static let patience = 0.5

    /// Up to where the tracks are written.
    public private(set) var end: Double
    private var isLate = false

    public init(start: Double) { end = start }

    /// Takes sound from `start` on. Returns the seconds of silence to write before it, and how many of
    /// its first seconds are in the tracks already. Only the first sound of newly opened devices can be:
    /// the old ones recorded until then.
    public mutating func take(from start: Double, seconds: Double, isFirst: Bool) -> (silence: Double, written: Double) {
        isLate = false
        let gap = start - end
        end = max(end, start + seconds)
        if isFirst { return (max(gap, 0), min(max(-gap, 0), seconds)) }
        // Sound that comes late, after a moment when the Mac was busy, is never dropped.
        return (gap > Self.jitter ? gap : 0, 0)
    }

    /// Returns the seconds of silence to write because no sound comes. Call it again and again. Sound may
    /// only wait for its turn, so the first call that finds it late does nothing.
    public mutating func wait(until now: Double) -> Double {
        let gap = now - Self.patience - end
        guard gap > 0 else {
            isLate = false
            return 0
        }
        guard isLate else {
            isLate = true
            return 0
        }
        end += gap
        return gap
    }
}
