/// A piece of the user's track, on its way to the transcription.
public enum MicPiece: Equatable, Sendable {
    /// Not surely muted, so it is transcribed.
    case heard([Float], start: Int)
    /// The user was muted. It has no samples, so that nobody can pass them on.
    case muted(count: Int, start: Int)
}

/// Holds the user's audio back until it is certain whether they were muted while it was recorded.
/// Counts in frames from the start of the recording.
public struct MicGate: Sendable {
    private let rate: Double
    private var held: [Float] = []
    private var start = 0

    public init(rate: Double) { self.rate = rate }

    /// Takes the next audio, and returns what comes before `settledUntil` seconds, in order.
    public mutating func pass(_ samples: [Float], muted: MutedTime, settledUntil: Double) -> [MicPiece] {
        held += samples
        let settled = settledUntil * rate
        let count = settled >= Double(start + held.count) ? held.count : max(Int(settled) - start, 0)
        guard count > 0 else { return [] }
        let pieces = muted.cut(start..<start + count, rate: rate).map { piece in
            piece.isMuted ? MicPiece.muted(count: piece.frames.count, start: piece.frames.lowerBound)
                : .heard(Array(held[piece.frames.lowerBound - start..<piece.frames.upperBound - start]), start: piece.frames.lowerBound)
        }
        held.removeFirst(count)
        start += count
        return pieces
    }
}
