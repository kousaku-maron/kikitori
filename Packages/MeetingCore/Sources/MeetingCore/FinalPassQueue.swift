import Foundation

/// The meetings whose final pass a quit cut short or kept waiting, in order, for the next launch
/// (docs/meeting-folder.md). A pass leaves the file as it starts and comes back only when the user
/// quits, so a pass that crashes the app does not do so again at every launch.
public struct FinalPassStore {
    static let fileName = "final-passes.json"

    let directory: URL
    private var file: URL { directory.appendingPathComponent(Self.fileName) }

    public init(directory: URL) { self.directory = directory }

    public func load() -> [String] {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
    }

    public func save(_ ids: [String]) {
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
