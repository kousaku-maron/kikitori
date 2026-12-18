import Foundation

/// One stretch of time in which one source says one person (or one voice) was speaking. Every way
/// of telling speakers apart reports in this shape, and `SpeakerNamer` alone turns cues into names.
public struct SpeakerCue: Equatable, Sendable {
    public enum Who: Hashable, Sendable {
        case person(String)
        /// A voice that speaker separation told apart but cannot name.
        case voice(String)
        /// Someone on the page whose name the user took away. Still evidence that a voice is not
        /// somebody else's.
        case unnamed
    }

    /// Where a cue came from. Open, so a file written by a later version still reads.
    public struct Source: RawRepresentable, Hashable, Sendable {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }

        /// The speaking marker on a Meet tile, read through accessibility.
        public static let ax = Source(rawValue: "ax")
        /// The bars in a Meet tile's microphone icon, read from the window's pixels while the camera
        /// is on and accessibility says nothing.
        public static let screen = Source(rawValue: "screen")
        /// The call had one other person, so everything on the other track is theirs.
        public static let oneOnOne = Source(rawValue: "one-on-one")
        /// Speaker separation on the other track. Says which voice, not whose.
        public static let voice = Source(rawValue: "voice")

        /// Whether it saw a person on the page, even one whose name was taken away.
        var sawPerson: Bool { self == .ax || self == .screen }
    }

    /// Seconds from the start of the recording.
    public var start: Double
    public var end: Double
    public var who: Who
    /// 0 to 1.
    public var confidence: Double
    public var source: Source

    public init(start: Double, end: Double, who: Who, confidence: Double = 1, source: Source) {
        self.start = start
        self.end = end
        self.who = who
        self.confidence = confidence
        self.source = source
    }

    public var name: String? { if case .person(let name) = who { name } else { nil } }
    public var voice: String? { if case .voice(let id) = who { id } else { nil } }
}

/// `speakers.jsonl` in the meeting folder: one cue per line (see docs/meeting-folder.md).
public enum SpeakerLog {
    private struct Line: Codable {
        var start: Double
        var end: Double
        var name: String?
        var voice: String?
        var confidence: Double?
        var source: String
    }

    public static func encode(_ cues: [SpeakerCue]) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var data = Data()
        for cue in cues {
            var line = Line(start: rounded(cue.start), end: rounded(cue.end), source: cue.source.rawValue)
            switch cue.who {
            case .person(let name): line.name = name
            case .voice(let id): line.voice = id
            case .unnamed: break
            }
            if cue.confidence != 1 { line.confidence = cue.confidence }
            guard let json = try? encoder.encode(line) else { continue }
            data.append(json)
            data.append(0x0A)
        }
        return data
    }

    /// Skips lines it cannot read, such as the half-written last line after a crash.
    public static func decode(_ data: Data) -> [SpeakerCue] {
        data.split(separator: 0x0A).compactMap { raw in
            guard let line = try? JSONDecoder().decode(Line.self, from: Data(raw)), line.end > line.start,
                  let who = line.name.map(SpeakerCue.Who.person) ?? line.voice.map(SpeakerCue.Who.voice)
                    ?? (SpeakerCue.Source(rawValue: line.source).sawPerson ? .unnamed : nil) else { return nil }
            return SpeakerCue(start: line.start, end: line.end, who: who, confidence: line.confidence ?? 1,
                              source: .init(rawValue: line.source))
        }
    }

    /// Replaces one person's name on every line, or takes it away when `new` is nil. Other
    /// lines stay byte for byte, including ones this version cannot read.
    public static func renaming(_ old: String, to new: String?, in data: Data) -> Data {
        var result = Data()
        for raw in data.split(separator: 0x0A) {
            var kept = Data(raw)
            if var object = (try? JSONSerialization.jsonObject(with: kept)) as? [String: Any], object["name"] as? String == old {
                object["name"] = new
                kept = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? kept
            }
            result.append(kept)
            result.append(0x0A)
        }
        return result
    }

    private static func rounded(_ seconds: Double) -> Double { (seconds * 100).rounded() / 100 }
}
