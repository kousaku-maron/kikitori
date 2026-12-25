import Foundation

/// A stretch of one recorded track, to listen to.
public struct VoiceClip: Equatable, Sendable {
    public let file: URL
    /// Seconds from the start of the recording, which is also the start of the file.
    public let start: Double
    public let end: Double

    /// The first word begins a little before the time of its line, and the last one ends a little after.
    static let lead = 0.5, tail = 0.3

    /// From one of the lines of `joined` to the end of its last. nil when its side has no audio.
    public init?(of joined: JoinedSegments, from line: Int = 0, in folder: URL) {
        guard let file = MeetingStore.voiceFile(of: joined.first.speaker, in: folder) else { return nil }
        let lines = joined.segments[min(max(line, 0), joined.segments.count - 1)...]
        self.file = file
        start = max(lines.first!.start - Self.lead, 0)
        end = lines.map(\.end).max()! + Self.tail
    }

    /// The part of a file with `length` frames. nil when the file ends before it.
    public func frames(rate: Double, length: Int64) -> Range<Int64>? {
        let first = Int64((start * rate).rounded()), last = min(Int64((end * rate).rounded()), length)
        return first < last ? first..<last : nil
    }
}

extension MeetingStore {
    /// The track to hear one side on: for 自分, the one without the echo when there is one.
    static func voiceFile(of speaker: Speaker, in folder: URL) -> URL? {
        (speaker == .me ? [micEchoCancelledFileName, micFileName] : [systemFileName]).map(folder.appendingPathComponent)
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }
}

/// Which line of a bubble is at which row of its text, by the number of letters.
public struct BubbleRows {
    /// Where each line starts, in rows from the top.
    private let starts: [Double]
    private let rows: Int
    /// A line that starts this far into a row still counts as starting with it.
    private static let slack = 0.25

    public init(_ joined: JoinedSegments, rows: Int) {
        let lengths = joined.segments.map { Double($0.text.count) }
        let all = max(lengths.reduce(0, +), 1)
        var before = 0.0
        starts = lengths.map { length in
            defer { before += length }
            return before / all * Double(rows)
        }
        self.rows = rows
    }

    /// The line that a row begins with, so that all of the row is heard.
    public func line(atRow row: Int) -> Int { starts.lastIndex { $0 <= Double(row) + Self.slack } ?? 0 }

    /// The first row that `line(atRow:)` gives `line` for.
    public func row(ofLine line: Int) -> Int {
        guard starts.indices.contains(line) else { return 0 }
        return min(max(Int((starts[line] - Self.slack).rounded(.up)), 0), max(rows - 1, 0))
    }
}
