import Foundation

/// Which meetings the list shows.
enum MeetingScope: Hashable {
    case all
    case unfiled
    case folder(MeetingFolders.Folder.ID)
}

/// The on-disk contract for `kikitori/folders.json` (see docs/meeting-folder.md).
/// Folders live outside the meeting folders, so filing a meeting never rewrites it.
/// A meeting is in at most one folder; a meeting with no entry is unfiled.
struct MeetingFolders: Codable, Equatable {
    struct Folder: Codable, Equatable, Identifiable {
        var id: String
        var name: String
    }

    static let currentVersion = 1

    var version = currentVersion
    /// In display order.
    private(set) var folders: [Folder] = []
    /// Meeting id → folder id. May name meetings that are gone; readers skip those.
    private(set) var meetings: [String: Folder.ID] = [:]

    static let defaultFolderName = "新しいフォルダ"

    func folder(of meetingID: String) -> Folder? {
        meetings[meetingID].flatMap { id in folders.first { $0.id == id } }
    }

    func contains(_ meetingID: String, in scope: MeetingScope) -> Bool {
        switch scope {
        case .all: true
        case .unfiled: meetings[meetingID] == nil
        case .folder(let id): meetings[meetingID] == id
        }
    }

    /// Appends a folder and returns its id. A blank name becomes "新しいフォルダ" (or "新しいフォルダ 2", ...).
    @discardableResult
    mutating func create(named name: String, id: Folder.ID = UUID().uuidString) -> Folder.ID {
        folders.append(Folder(id: id, name: cleaned(name) ?? unusedDefaultName()))
        return id
    }

    /// A blank name leaves the folder as it was.
    mutating func rename(_ id: Folder.ID, to name: String) {
        guard let index = folders.firstIndex(where: { $0.id == id }), let name = cleaned(name) else { return }
        folders[index].name = name
    }

    /// Removes the folder only. Its meetings become unfiled.
    mutating func delete(_ id: Folder.ID) {
        folders.removeAll { $0.id == id }
        meetings = meetings.filter { $0.value != id }
    }

    /// Files the meeting in `folder`, out of any other one. `nil` unfiles it.
    mutating func move(_ meetingID: String, to folder: Folder.ID?) {
        if let folder, !folders.contains(where: { $0.id == folder }) { return }
        meetings[meetingID] = folder
    }

    /// Drops what a hand edit or a bug could leave behind: repeated folder ids and
    /// entries that point at no folder.
    fileprivate func normalized() -> MeetingFolders {
        var copy = self
        var seen = Set<Folder.ID>()
        copy.folders = folders.filter { seen.insert($0.id).inserted }
        copy.meetings = meetings.filter { seen.contains($0.value) }
        return copy
    }

    private func cleaned(_ name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func unusedDefaultName() -> String {
        let names = Set(folders.map(\.name))
        let base = Self.defaultFolderName
        return names.contains(base) ? (2...).lazy.map { "\(base) \($0)" }.first { !names.contains($0) }! : base
    }
}

/// Reads and writes `folders.json`. A missing file is an empty set of folders. A file this
/// version cannot read (broken JSON, a newer `version`) is moved aside to `folders.json.broken`,
/// so the app starts empty instead of failing, and the next save does not destroy it.
struct MeetingFolderStore {
    static let fileName = "folders.json"
    static let brokenFileName = "folders.json.broken"

    /// `~/Library/Application Support/kikitori/`, the parent of `meetings/`.
    static var defaultDirectory: URL { MeetingStore.meetingsRoot.deletingLastPathComponent() }

    let directory: URL
    var file: URL { directory.appendingPathComponent(Self.fileName) }

    init(directory: URL = Self.defaultDirectory) {
        self.directory = directory
    }

    func load() -> MeetingFolders {
        guard let data = try? Data(contentsOf: file) else { return MeetingFolders() }
        if let folders = try? JSONDecoder().decode(MeetingFolders.self, from: data),
           folders.version == MeetingFolders.currentVersion {
            return folders.normalized()
        }
        log.error("folders.json is unreadable; moved aside to \(Self.brokenFileName, privacy: .public)")
        let broken = directory.appendingPathComponent(Self.brokenFileName)
        try? FileManager.default.removeItem(at: broken)
        try? FileManager.default.moveItem(at: file, to: broken)
        return MeetingFolders()
    }

    func save(_ folders: MeetingFolders) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try MeetingStore.writeAtomically(try encoder.encode(folders), named: Self.fileName, in: directory)
    }
}
