import Foundation
import KikitoriR2
import SpeakerCues

/// The on-disk contract for `<meetings>/<id>/meeting.json`.
/// Other processes (the future MCP server) read this, so changes must bump `version`.
public struct MeetingRecord: Codable {
    /// recording → transcribing → done. `interrupted`: the app quit or crashed before `done`.
    public enum State: String, Codable { case recording, transcribing, done, interrupted }

    public struct Devices: Codable {
        public var mic: String
        public var system: String

        public init(mic: String, system: String) { (self.mic, self.system) = (mic, system) }
    }

    var version = 1
    public var id: String
    public var state: State
    public var startedAt: Date
    public var endedAt: Date?
    var sampleRate: Double
    var devices: Devices
    /// Set by the user, or from the Google Meet page while it is empty. Only `MeetingStore.setTitle`
    /// changes it; other writes keep what is on disk.
    public var title: String?
    /// The ID of the Mac that recorded it (`MacIdentity`). nil when a version up to 0.10 did.
    var recordedBy: String?

    fileprivate enum CodingKeys: String, CodingKey, CaseIterable {
        case version, id, state, startedAt, endedAt, sampleRate, devices, title, recordedBy
    }

    public init(id: String, state: State, startedAt: Date, endedAt: Date? = nil, sampleRate: Double, devices: Devices, title: String? = nil, recordedBy: String? = nil) {
        (self.id, self.state, self.startedAt, self.endedAt) = (id, state, startedAt, endedAt)
        (self.sampleRate, self.devices, self.title, self.recordedBy) = (sampleRate, devices, title, recordedBy)
    }

    /// The title, or one made from the start time when the user has not set one.
    public var displayTitle: String { title ?? meetingTitle(startedAt) }
}

/// `participants.json`: the others in the call, as the Google Meet page showed them.
struct CallParticipants: Codable {
    var version = 1
    var names: [String]
}

public enum MeetingStore {
    #if DEBUG
    /// For tests that stop the app between two writes.
    nonisolated(unsafe) static var beforeWrite: (() throws -> Void)?
    #endif

    public static let micFileName = "mic.caf"
    public static let systemFileName = "system.caf"
    /// `mic.caf` at 16 kHz with the echo of `system.caf` removed (WebRTC AEC3).
    public static let micEchoCancelledFileName = "mic.aec.caf"
    static let audioFileNames = [micFileName, systemFileName, micEchoCancelledFileName]
    static let recordFileName = "meeting.json"
    public static let transcriptFileName = "transcript.json"
    public static let transcriptMarkdownFileName = "transcript.md"
    /// Who spoke when, one stretch per line. Missing when nobody could be told apart.
    public static let speakersFileName = "speakers.jsonl"
    /// When the user turned their microphone in the call on and off. Missing when no call was read.
    public static let micStateFileName = "mic-state.jsonl"
    /// The others in the call, also those who said nothing. Missing when nobody was surely read.
    static let participantsFileName = "participants.json"

    public static var meetingsRoot: URL {
        AppEdition.current.dataDirectory.appendingPathComponent("meetings", isDirectory: true)
    }

    /// Stable id derived from the local start time and the Mac, e.g. `20261218-101530-a7k2`, so that no
    /// two Macs give the same one.
    public static func makeID(startedAt: Date, on mac: MacIdentity = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "\(formatter.string(from: startedAt))-\(mac.code)"
    }

    /// Creates a new folder; never reuses one (two starts in the same second, or the repeated
    /// hour when daylight saving ends, get `-2`, `-3`, ...), nor the id of a meeting in `deleted`.
    public static func createFolder(id: String, in root: URL = meetingsRoot, avoiding deleted: Set<String> = []) throws -> (id: String, folder: URL) {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for suffix in 1...100 {
            let candidate = suffix == 1 ? id : "\(id)-\(suffix)"
            if deleted.contains(candidate) { continue }
            let folder = root.appendingPathComponent(candidate, isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                return (candidate, folder)
            } catch CocoaError.fileWriteFileExists {
                continue
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    /// Deletes a meeting for good. meeting.json goes last, so that a meeting only partly deleted is
    /// still in the list and can be deleted again.
    public static func delete(_ folder: URL) throws {
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        for file in files where file.lastPathComponent != recordFileName { try FileManager.default.removeItem(at: file) }
        try FileManager.default.removeItem(at: folder)
    }

    /// Deletes the recorded tracks for good. Everything else stays as it is.
    public static func deleteAudio(in folder: URL) throws {
        for file in audioFileNames.map(folder.appendingPathComponent) where FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.removeItem(at: file)
        }
    }

    /// What a meeting takes on the disk, in bytes.
    public static func size(of folder: URL) -> Int {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).compactMap(allocatedSize).reduce(0, +)
    }

    /// What the recorded tracks take, in bytes. nil when there are none, as after `deleteAudio`.
    public static func audioSize(in folder: URL) -> Int? {
        let sizes = audioFileNames.compactMap { allocatedSize(folder.appendingPathComponent($0)) }
        return sizes.isEmpty ? nil : sizes.reduce(0, +)
    }

    private static func allocatedSize(_ file: URL) -> Int? {
        (try? file.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize
    }

    public static func hasTranscript(in folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(transcriptFileName).path)
    }

    /// Whether the final pass wrote down the whole conversation by `date`, so the audio is not the
    /// only record of any of it. A final pass that failed, has gaps, or heard nothing does not count.
    /// The time is transcript.json's own; correcting a speaker's name starts it over.
    public static func isTranscribed(in folder: URL, by date: Date) -> Bool {
        let file = folder.appendingPathComponent(transcriptFileName)
        guard let written = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate, written <= date,
              let transcript = readTranscript(in: folder) else { return false }
        return transcript.pass == .final && transcript.missing.isEmpty && !transcript.visibleSegments.isEmpty
    }

    /// Writes meeting.json. The title on disk wins over `record.title`, so the recorder and the
    /// library, which write state, never undo a rename made in the meantime.
    public static func write(_ record: MeetingRecord, to folder: URL) throws {
        var record = record
        record.title = (try? readRecord(in: folder))?.title
        try writeAtomically(try encoded(record, over: folder), named: recordFileName, in: folder)
    }

    /// Sets or, for a blank `title`, removes the title, leaving every other field as it is.
    /// Callers run on the main actor, as do all writers of meeting.json, so no write slips in
    /// between the read and the write.
    public static func setTitle(_ title: String?, in folder: URL) throws {
        var record = try readRecord(in: folder)
        let cleaned = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        record.title = cleaned?.isEmpty == false ? cleaned : nil
        try writeAtomically(try encoded(record, over: folder), named: recordFileName, in: folder)
    }

    /// Keeps the fields that another Mac, with a later version, added to the file.
    private static func encoded(_ record: MeetingRecord, over folder: URL) throws -> Data {
        let new = try encoder.encode(record)
        let known = Set(MeetingRecord.CodingKeys.allCases.map(\.rawValue))
        guard let old = (try? Data(contentsOf: folder.appendingPathComponent(recordFileName))).flatMap(JSONValue.parse)?.object,
              case let later = old.filter({ !known.contains($0.key) }), !later.isEmpty,
              let fields = JSONValue.parse(new)?.object else { return new }
        return try encoded(.object(fields.merging(later) { mine, _ in mine }))
    }

    /// Writes transcript.json and its Markdown copy (JSON first: it is the source of truth).
    public static func write(_ transcript: Transcript, record: MeetingRecord, to folder: URL) throws {
        try writeAtomically(try encoder.encode(transcript), named: transcriptFileName, in: folder)
        try writeAtomically(markdown(transcript, record: record, in: folder), named: transcriptMarkdownFileName, in: folder)
    }

    public static func markdown(_ transcript: Transcript, record: MeetingRecord, in folder: URL) -> Data {
        Data(TranscriptMarkdown.render(transcript, record: record, cues: readSpeakerCues(in: folder)).utf8)
    }

    public static func readRecord(in folder: URL) throws -> MeetingRecord {
        try decoder.decode(MeetingRecord.self, from: Data(contentsOf: folder.appendingPathComponent(recordFileName)))
    }

    public static func readTranscript(in folder: URL) -> Transcript? {
        (try? Data(contentsOf: folder.appendingPathComponent(transcriptFileName))).flatMap {
            try? decoder.decode(Transcript.self, from: $0)
        }
    }

    public static func readSpeakerCues(in folder: URL) -> [SpeakerCue] {
        (try? Data(contentsOf: folder.appendingPathComponent(speakersFileName))).map(SpeakerLog.decode) ?? []
    }

    public static func readParticipants(in folder: URL) -> [String] {
        (try? Data(contentsOf: folder.appendingPathComponent(participantsFileName)))
            .flatMap { try? decoder.decode(CallParticipants.self, from: $0) }?.names ?? []
    }

    public static func writeParticipants(_ names: [String], to folder: URL) throws {
        try writeAtomically(try encoder.encode(CallParticipants(names: names)), named: participantsFileName, in: folder)
    }

    /// Empty for a meeting without mic-state.jsonl, so all of it is transcribed.
    public static func readMutedTime(in folder: URL) -> MutedTime {
        MutedTime((try? Data(contentsOf: folder.appendingPathComponent(micStateFileName))).map(MicLog.decode) ?? [])
    }

    /// Replaces speakers.jsonl, or removes it when there is nothing to say.
    public static func writeSpeakerCues(_ cues: [SpeakerCue], to folder: URL) throws {
        if cues.isEmpty {
            let file = folder.appendingPathComponent(speakersFileName)
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
        } else {
            try writeAtomically(SpeakerLog.encode(cues), named: speakersFileName, in: folder)
        }
    }

    /// Adds lines after the ones in speakers.jsonl, which stay byte for byte.
    public static func addSpeakerCues(_ cues: [SpeakerCue], to folder: URL) throws {
        let old = try Data(contentsOf: folder.appendingPathComponent(speakersFileName))
        let gap = old.isEmpty || old.last == 0x0A ? Data() : Data([0x0A])
        try writeAtomically(old + gap + SpeakerLog.encode(cues), named: speakersFileName, in: folder)
    }

    public static func append(_ data: Data, to name: String, in folder: URL) throws {
        let file = folder.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: file.path) else { return try data.write(to: file) }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
    }

    /// Gives every line of one person another name, or none. The cues change too, so 清書し直す
    /// keeps the correction. Someone without a line is taken off the participants instead: a line
    /// that was not theirs does not mean that they were not there.
    public static func renameSpeaker(_ old: String, to new: String?, in folder: URL) throws {
        // In the JSON itself, so that what this version does not know stays in it.
        func json(_ name: String) -> JSONValue? { (try? Data(contentsOf: folder.appendingPathComponent(name))).flatMap(JSONValue.parse) }
        let found = readTranscript(in: folder)
        let participants = readParticipants(in: folder)
        if participants.contains(old), new != nil || found?.speakerNames.contains(old) != true, var file = json(participantsFileName) {
            let renamed = participants.compactMap { $0 == old ? new : $0 }
            file["names"] = .array(renamed.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }.map(JSONValue.string))
            try writeAtomically(try encoded(file), named: participantsFileName, in: folder)
        }
        guard found != nil, var transcript = json(transcriptFileName) else { return }
        let cues = folder.appendingPathComponent(speakersFileName)
        if FileManager.default.fileExists(atPath: cues.path) {
            try writeAtomically(SpeakerLog.renaming(old, to: new, in: Data(contentsOf: cues)), named: speakersFileName, in: folder)
        }
        transcript["segments"] = .array(NamedLines(transcript: transcript).renamed([old: new]).values)
        try writeAtomically(try encoded(transcript), named: transcriptFileName, in: folder)
        // After the cues, which the Markdown needs.
        guard let renamed = readTranscript(in: folder) else { return }
        try writeAtomically(markdown(renamed, record: try readRecord(in: folder), in: folder), named: transcriptMarkdownFileName, in: folder)
    }

    static func encoded(_ value: JSONValue) throws -> Data { try encoder.encode(value) }

    /// transcript.md for the other files of a meeting. nil when they cannot be read.
    static func markdown(of files: SyncedFiles) -> Data? {
        guard let record = files[recordFileName].flatMap({ try? decoder.decode(MeetingRecord.self, from: $0) }),
              let transcript = files[transcriptFileName].flatMap({ try? decoder.decode(Transcript.self, from: $0) }) else { return nil }
        return Data(TranscriptMarkdown.render(transcript, record: record, cues: files[speakersFileName].map(SpeakerLog.decode) ?? []).utf8)
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    /// Writes to a temporary file in the same directory, then renames it over the target,
    /// so readers never see a half-written file.
    public static func writeAtomically(_ data: Data, named name: String, in folder: URL) throws {
        #if DEBUG
        try beforeWrite?()
        #endif
        let target = folder.appendingPathComponent(name)
        let temp = folder.appendingPathComponent(".\(name).\(UUID().uuidString).tmp")
        try data.write(to: temp)
        guard rename(temp.path, target.path) == 0 else {
            let code = errno
            try? FileManager.default.removeItem(at: temp)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
    }
}
