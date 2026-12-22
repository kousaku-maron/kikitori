import Foundation

/// The meetings whose final pass a quit cut short or kept waiting, in order, for the next launch
/// (docs/meeting-folder.md). A pass leaves the file as it starts and comes back only when the user
/// quits, so a pass that crashes the app does not do so again at every launch.
struct FinalPassStore {
    static let fileName = "final-passes.json"

    let directory: URL
    private var file: URL { directory.appendingPathComponent(Self.fileName) }

    func load() -> [String] {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
    }

    func save(_ ids: [String]) {
        do {
            if ids.isEmpty {
                if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
            } else {
                try MeetingStore.writeAtomically(try JSONEncoder().encode(ids), named: Self.fileName, in: directory)
            }
        } catch {
            log.error("\(Self.fileName, privacy: .public) write failed: \(String(describing: error), privacy: .public)")
        }
    }
}

/// Lets a recording go before the final pass of an earlier meeting. Both may use the same Groq
/// limits, so while a recording runs the pass sends one chunk at a time, and none while a live
/// chunk waits for its text.
@MainActor
final class LiveFirst {
    var isRecording = false
    private var liveChunks = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    nonisolated init() {}

    /// How many chunks the final pass may have on their way.
    var chunksAtOnce: Int { isRecording ? 1 : 2 }

    /// Runs the request for a live chunk.
    func live<T>(_ request: () async throws -> T) async rethrows -> T {
        liveChunks += 1
        defer {
            liveChunks -= 1
            if liveChunks == 0 {
                waiting.forEach { $0.resume() }
                waiting = []
            }
        }
        return try await request()
    }

    /// Returns when no live chunk waits.
    func turn() async {
        while liveChunks > 0 { await withCheckedContinuation { waiting.append($0) } }
    }
}
