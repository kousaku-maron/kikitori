import Foundation

/// Bucket object layout constants shared by the macOS app and the CLI (see docs/r2-sync.md).
public enum R2Layout {
    public static let indexKey = "index.json"
    public static let foldersKey = "folders.json"
    public static let meetingsPrefix = "meetings/"

    /// Only lightweight metadata and transcript files are uploaded; audio files never leave the Mac.
    public static let syncedMeetingFiles = [
        "meeting.json",
        "transcript.json",
        "transcript.md",
        "speakers.jsonl",
        "participants.json",
    ]

    public static func meetingPrefix(id: String) -> String {
        "\(meetingsPrefix)\(id)/"
    }

    public static func objectKey(meetingId: String, fileName: String) -> String {
        "\(meetingPrefix(id: meetingId))\(fileName)"
    }

    public static func contentType(for fileName: String) -> String {
        if fileName.hasSuffix(".json") { return "application/json; charset=utf-8" }
        if fileName.hasSuffix(".jsonl") { return "application/x-ndjson; charset=utf-8" }
        if fileName.hasSuffix(".md") { return "text/markdown; charset=utf-8" }
        return "application/octet-stream"
    }

    public static func isSyncedFileName(_ name: String) -> Bool {
        syncedMeetingFiles.contains(name)
    }
}

/// Lightweight bucket index (`index.json`, version 1) so CLI list and metadata search take one GET.
public struct R2Index: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public var version: Int = currentVersion
    public var updatedAt: Date
    public var folders: [R2Folder]
    public var meetings: [R2MeetingSummary]

    public init(version: Int = currentVersion, updatedAt: Date, folders: [R2Folder], meetings: [R2MeetingSummary]) {
        self.version = version
        self.updatedAt = updatedAt
        self.folders = folders
        self.meetings = meetings
    }
}

public struct R2Folder: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

public struct R2FoldersDocument: Codable, Equatable, Sendable {
    public var version: Int
    public var folders: [R2Folder]
    public var meetings: [String: String]

    public init(version: Int = 1, folders: [R2Folder] = [], meetings: [String: String] = [:]) {
        self.version = version
        self.folders = folders
        self.meetings = meetings
    }
}

public struct R2MeetingSummary: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var state: String
    public var startedAt: Date
    public var endedAt: Date?
    public var title: String?
    public var folderId: String?
    public var folderName: String?
    public var participants: [String]
    public var hasTranscript: Bool
    public var pass: String?
    public var segmentCount: Int
    public var files: [String]

    public init(
        id: String,
        state: String,
        startedAt: Date,
        endedAt: Date? = nil,
        title: String? = nil,
        folderId: String? = nil,
        folderName: String? = nil,
        participants: [String] = [],
        hasTranscript: Bool = false,
        pass: String? = nil,
        segmentCount: Int = 0,
        files: [String] = []
    ) {
        self.id = id
        self.state = state
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.title = title
        self.folderId = folderId
        self.folderName = folderName
        self.participants = participants
        self.hasTranscript = hasTranscript
        self.pass = pass
        self.segmentCount = segmentCount
        self.files = files
    }

    public var displayTitle: String {
        if let title, !title.isEmpty { return title }
        return id
    }
}

public struct R2MeetingRecord: Codable, Equatable, Sendable {
    public var version: Int
    public var id: String
    public var state: String
    public var startedAt: Date
    public var endedAt: Date?
    public var title: String?
    public var sampleRate: Double?

    public init(
        version: Int = 1,
        id: String,
        state: String,
        startedAt: Date,
        endedAt: Date? = nil,
        title: String? = nil,
        sampleRate: Double? = nil
    ) {
        self.version = version
        self.id = id
        self.state = state
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.title = title
        self.sampleRate = sampleRate
    }
}

public struct R2Transcript: Codable, Equatable, Sendable {
    public var version: Int
    public var meetingId: String
    public var pass: String
    public var model: String
    public var language: String
    public var segments: [R2TranscriptSegment]
    public var missing: [R2TranscriptGap]?

    public var visibleSegments: [R2TranscriptSegment] {
        segments.filter { $0.dropped == nil }
    }

    public init(
        version: Int = 1,
        meetingId: String,
        pass: String,
        model: String,
        language: String,
        segments: [R2TranscriptSegment],
        missing: [R2TranscriptGap]? = nil
    ) {
        self.version = version
        self.meetingId = meetingId
        self.pass = pass
        self.model = model
        self.language = language
        self.segments = segments
        self.missing = missing
    }
}

public struct R2TranscriptSegment: Codable, Equatable, Sendable {
    public var speaker: String
    public var start: Double
    public var end: Double
    public var text: String
    public var dropped: String?
    public var name: String?

    public var speakerDisplayName: String {
        if let name, !name.isEmpty { return name }
        return speaker == "me" ? "自分" : "相手"
    }

    public init(speaker: String, start: Double, end: Double, text: String, dropped: String? = nil, name: String? = nil) {
        self.speaker = speaker
        self.start = start
        self.end = end
        self.text = text
        self.dropped = dropped
        self.name = name
    }
}

public struct R2TranscriptGap: Codable, Equatable, Sendable {
    public var speaker: String
    public var start: Double
    public var end: Double

    public init(speaker: String, start: Double, end: Double) {
        self.speaker = speaker
        self.start = start
        self.end = end
    }
}

public enum R2JSON {
    public static func makeEncoder(pretty: Bool = true) -> JSONEncoder {
        let encoder = JSONEncoder()
        var formatting: JSONEncoder.OutputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        if pretty { formatting.insert(.prettyPrinted) }
        encoder.outputFormatting = formatting
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    public static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

public enum R2Formatting {
    public static func iso8601(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.string(from: date)
    }

    public static func timestamp(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }

    public static func parseDateFilter(_ string: String) -> Date? {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        if let date = iso.date(from: string) { return date }
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: string) { return date }
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(secondsFromGMT: 0)
        df.dateFormat = "yyyy-MM-dd"
        return df.date(from: string)
    }
}
