import Foundation
import MeetModel

/// The user's own microphone in the call.
public enum MicState: String, Codable, Sendable {
    case open, muted
    /// No window that can be believed says it: not in a call, hidden, or two calls that disagree.
    case unknown

    /// What the windows that show the call agree on.
    public init(_ readings: [Reading]) {
        let answers = Set(readings.filter(\.inCall).map(\.micMuted))
        switch answers.subtracting([nil]) {
        case [true]: self = .muted
        case [false]: self = .open
        default: self = .unknown
        }
    }
}

/// The microphone is in `state` from `start` (seconds from the start of the recording) until the next change.
public struct MicChange: Equatable, Sendable {
    public var start: Double
    public var state: MicState

    public init(start: Double, state: MicState) { (self.start, self.state) = (start, state) }
}

/// Turns looks at the call, taken a few times a second, into the times when the user was muted.
/// Everything that is not surely muted counts as not muted, so nothing said in the call is lost.
public struct MuteTracker {
    /// The first look to show a switch began at most 0.334 s after it (Dia, 80 switches, with the button
    /// and the shortcut, 2026-12-22). So the user counts as muted from this much before that look, and
    /// what they say after muting does not get through. It costs what they say in
    /// the last 0.2 to 0.6 s before they mute.
    public static let muteLag = 0.4
    /// The same for unmuting, with more to spare, because the first word after it matters most.
    public static let unmuteLag = 0.6
    /// Muted, then no answer, then muted again within this time is muted all along. When the tab is
    /// hidden, Meet takes up to 2.4 s to open its small window, or 3 s behind another window. The user
    /// can hardly unmute in between, because the button is out of sight too.
    public static let longestBlink = 4.0
    /// Looks further apart than this leave the time between them unknown.
    public static let longestGap = 1.0

    private enum Phase: Equatable {
        case known(MicState)
        /// Was muted until `since`, and nobody knows yet whether it still is.
        case lost(since: Double)
    }

    private var phase = Phase.known(.unknown)
    private var last = 0.0
    private var places: Set<Place> = []
    /// What is known for good is known up to here; the rest waits for the next looks.
    public private(set) var settledUntil = 0.0
    public private(set) var changes: [MicChange] = []

    public init() {}

    /// Takes what the windows with the call showed at `time`, and returns the changes that are now certain.
    @discardableResult
    public mutating func look(_ readings: [Reading], at time: Double) -> [MicChange] {
        // The first reading of a window that was out of sight may still be the old one.
        let trusted = readings.filter { places.contains($0.place) }
        places = Set(readings.map(\.place))
        // The small window is empty for a moment while it opens and closes, so only the page tells.
        let isOver = trusted.contains { $0.place == .page } && !trusted.contains(where: \.inCall)
        return look(MicState(trusted), callIsOver: isOver, at: time)
    }

    /// `callIsOver` ends a mute at once: what the user says after the call is not muted.
    @discardableResult
    public mutating func look(_ state: MicState, callIsOver: Bool = false, at time: Double) -> [MicChange] {
        // A look that took too long was given up already.
        guard time >= last else { return [] }
        let known = changes.count
        if time - last > Self.longestGap { move(to: .unknown, at: last) }
        move(to: state, at: time)
        if callIsOver { settle() }
        last = time
        settledUntil = switch phase {
        case .known(.unknown): time
        case .known: max(settledUntil, time - Self.unmuteLag)
        case .lost(let since): since
        }
        return Array(changes[known...])
    }

    /// Without a look for too long, nobody knows. A page that hangs must not hold the live text back.
    public mutating func wait(until time: Double) -> [MicChange] {
        time - last > Self.longestGap ? look(.unknown, at: time) : []
    }

    /// Ends the recording.
    public mutating func finish() -> [MicChange] {
        let known = changes.count
        settle()
        return Array(changes[known...])
    }

    /// Stops waiting for a muted microphone to show up again.
    private mutating func settle() {
        guard case .lost(let since) = phase else { return }
        phase = .known(.unknown)
        add(.unknown, at: since)
    }

    private mutating func move(to state: MicState, at time: Double) {
        switch (phase, state) {
        case (.known(let old), _) where old == state: return
        case (.known(.muted), .unknown):
            phase = .lost(since: max(last - Self.unmuteLag, changes.last?.start ?? 0))
        case (.known(.unknown), _), (.known(.open), .unknown):
            phase = .known(state)
            add(state, at: time)
        case (.known, _):
            phase = .known(state)
            add(state, at: time - (state == .muted ? Self.muteLag : Self.unmuteLag))
        case (.lost(let since), .muted) where time - since <= Self.longestBlink:
            phase = .known(.muted)
        case (.lost(let since), .unknown) where time - since <= Self.longestBlink: return
        case (.lost(let since), _):
            phase = .known(state)
            add(.unknown, at: since)
            if state != .unknown { add(state, at: time) }
        }
    }

    private mutating func add(_ state: MicState, at time: Double) {
        changes.append(MicChange(start: max(time, changes.last?.start ?? 0), state: state))
    }
}

/// When the user was muted, as stretches in seconds that do not touch each other.
public struct MutedTime: Equatable, Sendable {
    public private(set) var stretches: [Range<Double>] = []

    public init() {}

    /// A recording that broke off while muted stays muted to its end.
    public init(_ changes: [MicChange]) {
        for (i, change) in changes.enumerated() where change.state == .muted {
            let end = i + 1 < changes.count ? changes[i + 1].start : .infinity
            guard end > change.start else { continue }
            if let last = stretches.last, last.upperBound >= change.start {
                stretches[stretches.count - 1] = last.lowerBound..<max(last.upperBound, end)
            } else {
                stretches.append(change.start..<end)
            }
        }
    }

    public var isEmpty: Bool { stretches.isEmpty }

    /// Cuts `frames` where the user muted and unmuted, at `rate` frames a second, in order.
    public func cut(_ frames: Range<Int>, rate: Double) -> [(frames: Range<Int>, isMuted: Bool)] {
        func frame(_ seconds: Double) -> Int { seconds.isFinite ? Int((seconds * rate).rounded()) : .max }
        var pieces: [(frames: Range<Int>, isMuted: Bool)] = []
        var at = frames.lowerBound
        for stretch in stretches {
            let muted = (frame(stretch.lowerBound)..<frame(stretch.upperBound)).clamped(to: at..<frames.upperBound)
            guard !muted.isEmpty else { continue }
            if at < muted.lowerBound { pieces.append((at..<muted.lowerBound, false)) }
            pieces.append((muted, true))
            at = muted.upperBound
        }
        if at < frames.upperBound { pieces.append((at..<frames.upperBound, false)) }
        return pieces
    }

    /// For each window of `width` frames, whether the user was muted in any of it.
    public func windows(count: Int, width: Int, rate: Double) -> [Bool] {
        var muted = [Bool](repeating: false, count: count)
        for piece in cut(0..<count * width, rate: rate) where piece.isMuted {
            for i in piece.frames.lowerBound / width...(piece.frames.upperBound - 1) / width { muted[i] = true }
        }
        return muted
    }
}

/// `mic-state.jsonl` in the meeting folder: one change per line (see docs/meeting-folder.md).
public enum MicLog {
    private struct Line: Codable { var start: Double; var state: String }

    public static func encode(_ changes: [MicChange]) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var data = Data()
        for change in changes {
            guard let json = try? encoder.encode(Line(start: (change.start * 100).rounded() / 100, state: change.state.rawValue)) else { continue }
            data.append(json)
            data.append(0x0A)
        }
        return data
    }

    /// A state of a later version counts as unknown. Lines that cannot be read are skipped, such as
    /// the half-written last line after a crash.
    public static func decode(_ data: Data) -> [MicChange] {
        data.split(separator: 0x0A).compactMap { raw in
            (try? JSONDecoder().decode(Line.self, from: Data(raw))).map {
                MicChange(start: $0.start, state: MicState(rawValue: $0.state) ?? .unknown)
            }
        }
    }
}
