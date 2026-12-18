#if os(macOS)
import Foundation
import MeetModel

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
#endif
