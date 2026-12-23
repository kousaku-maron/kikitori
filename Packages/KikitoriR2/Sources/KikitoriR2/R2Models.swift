import Foundation

/// Bucket object layout constants shared by the macOS app and the CLI (see docs/r2-sync.md).
public enum R2Layout {
    public static let indexKey = "index.json"
    public static let foldersKey = "folders.json"
    public static let meetingsPrefix = "meetings/"
    public static let deletedPrefix = "deleted/"
    /// Larger files of a meeting are not read, nor are larger lists of all meetings.
    public static let largestFile = 32 << 20
    public static let largestIndex = 64 << 20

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

    public static func markKey(id: String) -> String { "\(deletedPrefix)\(id).json" }

    /// Where the check of a new key writes. Apart from everything that is synced or listed, so one that
    /// stayed behind is nothing to anybody, and new each time, so that two Macs never meet.
    public static let checkPrefix = "kikitori-check/"
    static func makeCheckKey() -> String { "\(checkPrefix)\(UUID().uuidString.lowercased()).txt" }
    static let checkData = Data("kikitori\n".utf8)

    /// Whether `id` may name a folder: letters, digits, and hyphens only.
    public static func isMeetingID(_ id: String) -> Bool {
        (1...64).contains(id.utf8.count) && id.utf8.first != UInt8(ascii: "-") && id.utf8.allSatisfy {
            (0x30...0x39).contains($0) || (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0) || $0 == UInt8(ascii: "-")
        }
    }

    /// The meeting and the name of a file of a meeting, or nil for any other key.
    public static func meetingFile(key: String) -> (id: String, name: String)? {
        let parts = key.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, parts[0] + "/" == meetingsPrefix, isMeetingID(parts[1]), isSyncedFileName(parts[2]) else { return nil }
        return (parts[1], parts[2])
    }

    /// The meeting that a mark is for, or nil for any other key.
    public static func markedMeeting(key: String) -> String? {
        guard key.hasPrefix(deletedPrefix), key.hasSuffix(".json") else { return nil }
        let id = String(key.dropFirst(deletedPrefix.count).dropLast(5))
        return isMeetingID(id) ? id : nil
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
/// All Macs write it, each only its own changes. What this version does not know stays in it.
public struct R2Index: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public var version: Int = currentVersion
    public var updatedAt: Date
    public var folders: [R2Folder]
    public var meetings: [R2MeetingSummary]
    /// The ID of a Mac → its name to show. nil in an index of a version up to 0.10.
    public var macs: [String: String]?
    /// The ETag of the folders.json that the folders here come from.
    public var foldersEtag: String?
    public var unknown: [String: JSONValue] = [:]

    private enum CodingKeys: String, CodingKey, CaseIterable { case version, updatedAt, folders, meetings, macs, foldersEtag }

    public init(version: Int = currentVersion, updatedAt: Date, folders: [R2Folder], meetings: [R2MeetingSummary],
                macs: [String: String]? = nil, foldersEtag: String? = nil) {
        self.version = version
        self.updatedAt = updatedAt
        self.folders = folders
        self.meetings = meetings
        self.macs = macs
        self.foldersEtag = foldersEtag
    }

    /// Leaves out the meetings that it cannot read: the list can be made again from the files.
    public init(from decoder: Decoder) throws {
        struct Meeting: Decodable {
            let summary: R2MeetingSummary?
            init(from decoder: Decoder) throws { summary = try? R2MeetingSummary(from: decoder) }
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        folders = try container.decodeIfPresent([R2Folder].self, forKey: .folders) ?? []
        meetings = try container.decode([Meeting].self, forKey: .meetings).compactMap(\.summary)
        macs = try? container.decodeIfPresent([String: String].self, forKey: .macs)
        foldersEtag = try? container.decodeIfPresent(String.self, forKey: .foldersEtag)
        unknown = try UnknownFields.decode(from: decoder, besides: CodingKeys.self)
    }

    public func encode(to encoder: Encoder) throws {
        try UnknownFields.encode(unknown, to: encoder)
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(updatedAt, forKey: .updatedAt)
        try container.encode(folders, forKey: .folders)
        try container.encode(meetings, forKey: .meetings)
        try container.encodeIfPresent(macs, forKey: .macs)
        try container.encodeIfPresent(foldersEtag, forKey: .foldersEtag)
    }
}

/// `deleted/<id>.json`: nobody may bring this meeting back.
public struct R2DeletionMark: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public var version = currentVersion
    public var id: String
    public var deletedAt: Date
    /// When the recording ended. An old ID can also be that of another recording, of another Mac.
    public var endedAt: Date?

    public init(id: String, deletedAt: Date, endedAt: Date?) {
        self.id = id
        self.deletedAt = deletedAt
        self.endedAt = endedAt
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
    /// The ID of the Mac that recorded it. nil when a version up to 0.10 wrote this.
    public var recordedBy: String?
    /// File name → ETag of the files that this is about. A file with another ETag is being written.
    public var etags: [String: String]?
    public var unknown: [String: JSONValue] = [:]

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case id, state, startedAt, endedAt, title, folderId, folderName, participants, hasTranscript, pass, segmentCount, files, recordedBy, etags
    }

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
        files: [String] = [],
        recordedBy: String? = nil,
        etags: [String: String]? = nil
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
        self.recordedBy = recordedBy
        self.etags = etags
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        state = try container.decode(String.self, forKey: .state)
        startedAt = try container.decode(Date.self, forKey: .startedAt)
        endedAt = try container.decodeIfPresent(Date.self, forKey: .endedAt)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        folderId = try container.decodeIfPresent(String.self, forKey: .folderId)
        folderName = try container.decodeIfPresent(String.self, forKey: .folderName)
        participants = try container.decodeIfPresent([String].self, forKey: .participants) ?? []
        hasTranscript = try container.decodeIfPresent(Bool.self, forKey: .hasTranscript) ?? false
        pass = try container.decodeIfPresent(String.self, forKey: .pass)
        segmentCount = try container.decodeIfPresent(Int.self, forKey: .segmentCount) ?? 0
        files = try container.decodeIfPresent([String].self, forKey: .files) ?? []
        recordedBy = try container.decodeIfPresent(String.self, forKey: .recordedBy)
        etags = try container.decodeIfPresent([String: String].self, forKey: .etags)
        unknown = try UnknownFields.decode(from: decoder, besides: CodingKeys.self)
    }

    public func encode(to encoder: Encoder) throws {
        try UnknownFields.encode(unknown, to: encoder)
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(state, forKey: .state)
        try container.encode(startedAt, forKey: .startedAt)
        try container.encodeIfPresent(endedAt, forKey: .endedAt)
        try container.encodeIfPresent(title, forKey: .title)
        try container.encodeIfPresent(folderId, forKey: .folderId)
        try container.encodeIfPresent(folderName, forKey: .folderName)
        try container.encode(participants, forKey: .participants)
        try container.encode(hasTranscript, forKey: .hasTranscript)
        try container.encodeIfPresent(pass, forKey: .pass)
        try container.encode(segmentCount, forKey: .segmentCount)
        try container.encode(files, forKey: .files)
        try container.encodeIfPresent(recordedBy, forKey: .recordedBy)
        try container.encodeIfPresent(etags, forKey: .etags)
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
