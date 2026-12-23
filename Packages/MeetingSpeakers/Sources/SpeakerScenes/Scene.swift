import Foundation
import MeetModel
import SpeakerCues
import Synchronization

/// A recorded call that can be played back without a browser or a screen. Its folder holds
/// scene.json, ax.jsonl, truth.json, haas.json, and other.m4a (Scenes/README.md).
public struct Scene: Sendable {
    public var name: String
    public var folder: URL
    public var about: About
    public var truth: [Turn]
    /// What the model wrote for the other track. Times are from the start of the scene.
    public var reply: Reply

    public struct About: Codable, Sendable {
        public var note: String
        public var seconds: Double
        /// The least a run must reach, by how much of the app it covers.
        public var limits: [Run: Limit]

        public init(note: String, seconds: Double, limits: [Run: Limit]) {
            (self.note, self.seconds, self.limits) = (note, seconds, limits)
        }

        public func write(to folder: URL) throws {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try encoder.encode(self).write(to: folder.appendingPathComponent("scene.json"))
        }
    }

    public enum Run: String, Codable, Sendable, CodingKeyRepresentable {
        /// The page alone, on Linux too.
        case page
        /// The whole app, with the voices of the other track told apart. macOS only.
        case voices
    }

    public struct Limit: Codable, Sendable {
        public var right: Double
        public var wrong: Double
        public init(right: Double, wrong: Double) { (self.right, self.wrong) = (right, wrong) }
    }

    /// Someone on the other track speaking.
    public struct Turn: Codable, Equatable, Sendable {
        public var start: Double
        public var end: Double
        public var who: String
        public var text: String
        public init(start: Double, end: Double, who: String, text: String) {
            (self.start, self.end, self.who, self.text) = (start, end, who, text)
        }
    }

    /// The lines and the words of the model.
    public struct Reply: Codable, Equatable, Sendable {
        public struct Segment: Codable, Equatable, Sendable {
            public var start, end: Double
            public var text: String
            public init(start: Double, end: Double, text: String) { (self.start, self.end, self.text) = (start, end, text) }
        }
        public struct Word: Codable, Equatable, Sendable {
            public var word: String
            public var start, end: Double
            public init(word: String, start: Double, end: Double) { (self.word, self.start, self.end) = (word, start, end) }
        }
        public var segments: [Segment]
        public var words: [Word]
        public init(segments: [Segment], words: [Word]) { (self.segments, self.words) = (segments, words) }

        /// What the model would say about one piece of the track, with times from the piece's start. The
        /// app may cut the track elsewhere than it did when the reply was saved.
        public func piece(from start: Double, to end: Double) -> Reply {
            Reply(segments: segments.filter { start <= ($0.start + $0.end) / 2 && ($0.start + $0.end) / 2 < end }.map {
                var s = $0; s.start -= start; s.end -= start; return s
            }, words: words.filter { start <= ($0.start + $0.end) / 2 && ($0.start + $0.end) / 2 < end }.map {
                Word(word: $0.word, start: $0.start - start, end: $0.end - start)
            })
        }
    }

    public static let host = "meet.google.com"

    public init(folder: URL) throws {
        func read<T: Decodable>(_ type: T.Type, _ file: String) throws -> T {
            try JSONDecoder().decode(type, from: Data(contentsOf: folder.appendingPathComponent(file)))
        }
        name = folder.lastPathComponent
        self.folder = folder
        about = try read(About.self, "scene.json")
        truth = try read([Turn].self, "truth.json")
        reply = try read(Reply.self, "haas.json")
    }

    /// Every scene in the repository, by name.
    public static func all() throws -> [Scene] { try folders(with: "scene.json").map(Scene.init) }

    static func folders(with file: String) throws -> [URL] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("Scenes"), includingPropertiesForKeys: nil)
            .filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent(file).path) }
            .sorted { $0.path < $1.path }
    }

    /// What each window that could be seen said at each look, with its time.
    static func looks(in folder: URL) throws -> [(time: Double, readings: [Reading])] {
        if let known = known.withLock({ $0[folder.path] }) { return known }
        let looks = try ViewLog.read(Data(contentsOf: folder.appendingPathComponent("ax.jsonl")))
            .map { (time: $0.time, readings: Reading.seen(in: $0.views, host: host)) }
        known.withLock { $0[folder.path] = looks }
        return looks
    }

    /// Reading a log is most of the time of a replay, and the tests replay each call several times.
    private static let known = Mutex<[String: [(time: Double, readings: [Reading])]]>([:])

    /// The readings the app would have made, with their times.
    public func readings() throws -> [(time: Double, reading: Reading?)] {
        try Self.looks(in: folder).map { ($0.time, Reading.believed($0.readings)) }
    }

    /// When the user was muted.
    public func mutedTime() throws -> MutedTime { try Self.mutedTime(in: folder) }

    static func mutedTime(in folder: URL) throws -> MutedTime {
        var tracker = MuteTracker()
        for (time, readings) in try looks(in: folder) { tracker.look(readings, at: time) }
        _ = tracker.finish()
        return MutedTime(tracker.changes)
    }

    /// The other track's lines, named from the page alone.
    public func linesFromPage() throws -> [NamedLine] {
        var tracker = CueTracker()
        var cues: [SpeakerCue] = []
        for (time, reading) in try readings() { cues += tracker.look(reading, at: time) }
        cues = tracker.settle(cues + tracker.finish(), duration: about.seconds)
        return SpeakerNamer(cues: cues).lines(
            segments: reply.segments.map { TimedText(text: $0.text, start: $0.start, end: $0.end) },
            words: reply.words.map { TimedText(text: $0.word, start: $0.start, end: $0.end) }).flatMap { $0 }
    }
}
