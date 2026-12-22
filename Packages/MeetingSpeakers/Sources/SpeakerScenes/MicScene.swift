import Foundation
import MeetModel
import SpeakerCues

/// A recorded call in which the user turned the microphone on and off. Its folder holds ax.jsonl and
/// mic.json (Scenes/README.md).
public struct MicScene: Decodable, Sendable {
    /// When the microphone was switched, by the clock of ax.jsonl, and what it was then.
    public struct Switch: Codable, Sendable {
        public var time: Double
        public var muted: Bool
        public init(time: Double, muted: Bool) { (self.time, self.muted) = (time, muted) }
    }

    public var note: String
    public var seconds: Double
    /// Leaving the call ends a mute as well.
    public var switches: [Switch]
    private var folder: URL?

    public var name: String { folder?.lastPathComponent ?? "" }

    public static func all() throws -> [MicScene] {
        try Scene.folders(with: "mic.json").map { folder in
            var scene = try JSONDecoder().decode(MicScene.self, from: Data(contentsOf: folder.appendingPathComponent("mic.json")))
            scene.folder = folder
            return scene
        }
    }

    /// What each window showed at each look.
    public func looks() throws -> [(time: Double, readings: [Reading])] { try Scene.looks(in: folder!) }

    public func mutedTime() throws -> MutedTime { try Scene.mutedTime(in: folder!) }
}
