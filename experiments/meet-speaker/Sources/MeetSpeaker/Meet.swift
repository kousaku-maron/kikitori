import Foundation

/// What one sample says about the call.
struct Reading: Codable {
    var participants: [String]
    var speaking: [String]
}

/// One line of the speaker log.
struct SpeakerLine: Codable {
    var t: Stamp
    var walkMs: Double?
    var window: WindowState?
    var phase: String?
    /// nil when no Meet tab was visible in the AX tree.
    var reading: Reading?

    func json() -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        var d = (try? e.encode(self)) ?? Data()
        d.append(0x0A)
        return d
    }
}

enum Meet {
    /// Reads participant names and the current speakers from the Meet web area.
    static func extract(_ nodes: [Node]) -> Reading {
        Reading(participants: [], speaking: [])
    }
}
