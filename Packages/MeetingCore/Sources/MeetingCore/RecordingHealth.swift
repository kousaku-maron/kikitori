/// What keeps a running recording from getting everything.
public enum RecordingProblem: Hashable, Sendable {
    /// Neither side brings any sound.
    case noSound
    /// One side has no device that works, and the other goes on.
    case noMic, noSystem
    /// macOS gives silence instead of the other side, because the user has not allowed it.
    case systemNotAllowed
    /// The microphone gives nothing but zeros. Even a quiet room makes some noise.
    case micSilent
    /// Someone spoke in the call, and their side is nothing but zeros.
    case systemLost
    /// The other side has been nothing but zeros from the start, while other apps play. They may only
    /// be silent.
    case systemSilent
    /// The sound does not get into the files.
    case notWriting
    /// So many minutes or fewer are left before the disk is full: one of `DiskSpace.warnings`.
    case spaceLow(minutes: Int)

    /// Whether it is worth a word over the other apps.
    public var isCertain: Bool { self != .systemSilent }
}

/// How long a recording can go on with the space that is free.
public struct DiskSpace {
    /// Never filled: the final pass needs some, and a Mac without any stops working.
    public static let reserve: Int64 = 500_000_000
    /// Minutes at which to warn, the most urgent first.
    static let warnings = [10, 30, 120]
    /// A recording that would stop at once does not start.
    static let least = 2.0

    /// The two tracks, and the microphone without echo at 16 kHz, all 16-bit.
    public static func minutes(free: Int64, sampleRate: Double) -> Double {
        Double(free - reserve) / (sampleRate * 4 + 32_000) / 60
    }

    public static func canStart(free: Int64, sampleRate: Double = 48_000) -> Bool { minutes(free: free, sampleRate: sampleRate) >= least }

    private var warning: Int?

    public init() {}

    /// The warning that holds. It goes away only with clearly more space, not each time some is freed.
    public mutating func warning(minutes: Double) -> Int? {
        let now = Self.warnings.first { minutes < Double($0) }
        if let warning, minutes < Double(warning) * 1.2 { self.warning = min(warning, now ?? warning) } else { warning = now }
        return warning
    }
}

/// Finds the problems of a running recording. It gets what the app measured, one reading after
/// another, so that each rule can be tested without any device.
public struct RecordingHealth {
    /// One track. Times are seconds from the start of the recording.
    public struct Track: Sendable, Equatable {
        /// Since when these devices have given nothing but zeros. nil while there is sound.
        public var silentSince: Double?
        /// Whether these devices ever gave sound.
        public var wasHeard: Bool

        public init(silentSince: Double? = nil, wasHeard: Bool = false) { (self.silentSince, self.wasHeard) = (silentSince, wasHeard) }
    }

    public struct Reading: Sendable {
        public var at: Double
        /// When any sound last came, zeros included.
        public var lastSound: Double
        /// nil while no device records it.
        public var mic: Track?
        public var system: Track?
        /// In macOS or in the call.
        public var isMicMuted = false
        public var isSystemAllowed = true
        public var isAnotherAppPlaying = false
        /// How long the others spoke in the call since their side is silent.
        public var othersSpoke = 0.0
        /// The size of each file, or nil when it was not looked at.
        public var fileSizes: [Int64]?
        /// nil when it is not known.
        public var minutesLeft: Double?

        public init(at: Double, lastSound: Double, mic: Track?, system: Track?) {
            (self.at, self.lastSound, self.mic, self.system) = (at, lastSound, mic, system)
        }
    }

    private var space = DiskSpace()
    private var warning: Int?
    private var sizes: [Int64] = []
    /// When each file last grew.
    private var grew: [Double] = []
    private var isNotWriting = false

    public init() {}

    public mutating func look(_ reading: Reading) -> [RecordingProblem] {
        var problems: [RecordingProblem] = []
        if let sizes = reading.fileSizes { look(at: sizes, reading.at) }
        if isNotWriting { problems.append(.notWriting) }
        if reading.at - reading.lastSound > 3 {
            problems.append(.noSound)
        } else {
            if let problem = Self.problem(ofMic: reading) { problems.append(problem) }
            if let problem = Self.problem(ofSystem: reading) { problems.append(problem) }
        }
        if let minutes = reading.minutesLeft { warning = space.warning(minutes: minutes) }
        if let warning { problems.append(.spaceLow(minutes: warning)) }
        return problems
    }

    private static func problem(ofMic reading: Reading) -> RecordingProblem? {
        guard let mic = reading.mic else { return .noMic }
        guard let since = mic.silentSince, !reading.isMicMuted else { return nil }
        // A headset with a mute button of its own gives zeros too, so one that worked gets more time.
        return reading.at - since > (mic.wasHeard ? 300 : 60) ? .micSilent : nil
    }

    private static func problem(ofSystem reading: Reading) -> RecordingProblem? {
        guard let system = reading.system else { return .noSystem }
        guard let since = system.silentSince else { return nil }
        if !reading.isSystemAllowed { return .systemNotAllowed }
        if reading.othersSpoke > 5 { return .systemLost }
        return !system.wasHeard && reading.isAnotherAppPlaying && reading.at - since > 300 ? .systemSilent : nil
    }

    /// Silence is written too, so every file grows all the time.
    private mutating func look(at sizes: [Int64], _ time: Double) {
        if sizes.count != self.sizes.count { grew = sizes.map { _ in time } }
        for (index, old) in zip(sizes.indices, self.sizes) where sizes[index] > old { grew[index] = time }
        self.sizes = sizes
        isNotWriting = grew.contains { time - $0 > 12 }
    }
}

/// Which problems to show over the other apps: each once for as long as it lasts, and one that comes
/// and goes, as with a loose plug, at most once a minute.
public struct RecordingAlerts {
    static let pause = 60.0

    private var told: Set<RecordingProblem> = []
    private var times: [RecordingProblem: Double] = [:]

    public init() {}

    /// The problems to show at `time`, of all there are.
    public mutating func take(_ problems: [RecordingProblem], at time: Double) -> [RecordingProblem] {
        told.formIntersection(problems)
        let new = problems.filter { $0.isCertain && !told.contains($0) && time - (times[$0] ?? -.infinity) >= Self.pause }
        for problem in new {
            told.insert(problem)
            times[problem] = time
        }
        return new
    }
}
