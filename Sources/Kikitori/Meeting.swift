import Foundation

/// The on-disk contract for `<meetings>/<id>/meeting.json`.
/// Other processes (the future MCP server) read this, so changes must bump `version`.
struct MeetingRecord: Codable {
    enum State: String, Codable { case recording, done }

    struct Devices: Codable {
        var mic: String
        var system: String
    }

    var version = 1
    var id: String
    var state: State
    var startedAt: Date
    var endedAt: Date?
    var sampleRate: Double
    var devices: Devices
}

enum MeetingStore {
    static let micFileName = "mic.caf"
    static let systemFileName = "system.caf"
    /// `mic.caf` at 16 kHz with the echo of `system.caf` removed (WebRTC AEC3).
    static let micEchoCancelledFileName = "mic.aec.caf"
    static let recordFileName = "meeting.json"

    static var meetingsRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("kikitori/meetings", isDirectory: true)
    }

    /// Stable id derived from the local start time, e.g. `20261218-101530`.
    static func makeID(startedAt: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: startedAt)
    }

    static func createFolder(id: String) throws -> URL {
        let folder = meetingsRoot.appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Writes to a temporary file in the same directory, then renames it over `meeting.json`.
    static func write(_ record: MeetingRecord, to folder: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(record)

        let target = folder.appendingPathComponent(recordFileName)
        let temp = folder.appendingPathComponent(".\(recordFileName).\(UUID().uuidString).tmp")
        try data.write(to: temp)
        guard rename(temp.path, target.path) == 0 else {
            let code = errno
            try? FileManager.default.removeItem(at: temp)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
    }
}
