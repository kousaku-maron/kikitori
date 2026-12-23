import Foundation

/// Which meetings the list shows.
public enum MeetingScope: Hashable {
    case all
    case unfiled
    case folder(MeetingFolders.Folder.ID)
}

/// The on-disk contract for `kikitori/folders.json` (see docs/meeting-folder.md).
/// Folders live outside the meeting folders, so filing a meeting never rewrites it.
/// A meeting is in at most one folder; a meeting with no entry is unfiled.
public struct MeetingFolders: Codable, Equatable {
    public struct Folder: Codable, Equatable, Identifiable {
        public var id: String
        public var name: String
    }

    static let currentVersion = 1

    var version = currentVersion
    /// In display order.
    public private(set) var folders: [Folder] = []
    /// Meeting id → folder id. May name meetings that are gone; readers skip those.
    private(set) var meetings: [String: Folder.ID] = [:]

    static let defaultFolderName = "新しいフォルダ"

    public func folder(of meetingID: String) -> Folder? {
        meetings[meetingID].flatMap { id in folders.first { $0.id == id } }
    }

    public func contains(_ meetingID: String, in scope: MeetingScope) -> Bool {
        switch scope {
        case .all: true
        case .unfiled: meetings[meetingID] == nil
        case .folder(let id): meetings[meetingID] == id
        }
    }

    /// Appends a folder and returns its id. A blank name becomes "新しいフォルダ" (or "新しいフォルダ 2", ...).
    @discardableResult
    public mutating func create(named name: String, id: Folder.ID = UUID().uuidString) -> Folder.ID {
        folders.append(Folder(id: id, name: cleaned(name) ?? unusedDefaultName()))
        return id
    }

    /// A blank name leaves the folder as it was.
    public mutating func rename(_ id: Folder.ID, to name: String) {
        guard let index = folders.firstIndex(where: { $0.id == id }), let name = cleaned(name) else { return }
        folders[index].name = name
    }

    /// Removes the folder only. Its meetings become unfiled.
    public mutating func delete(_ id: Folder.ID) {
        folders.removeAll { $0.id == id }
        meetings = meetings.filter { $0.value != id }
    }

    /// Files the meeting in `folder`, out of any other one. `nil` unfiles it.
    public mutating func move(_ meetingID: String, to folder: Folder.ID?) {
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

    /// Puts what `local` changed since `base` on top of `remote`. A folder that either side deleted
    /// stays deleted, and its meetings are unfiled. `remoteIsWhole` is false when a version up to 0.10
    /// wrote `remote`, without knowing the other Macs' folders: then nothing missing in it was deleted.
    static func merged(base: MeetingFolders, local: MeetingFolders, remote: MeetingFolders, remoteIsWhole: Bool) -> MeetingFolders {
        func names(_ folders: MeetingFolders) -> [Folder.ID: String] {
            Dictionary(folders.folders.map { ($0.id, $0.name) }) { first, _ in first }
        }
        let (old, mine, theirs) = (names(base), names(local), names(remote))
        var merged = MeetingFolders()
        for id in remote.folders.map(\.id) + local.folders.map(\.id).filter({ theirs[$0] == nil }) {
            if old[id] != nil, mine[id] == nil || (remoteIsWhole && theirs[id] == nil) { continue }
            let isMine = mine[id] != nil && (mine[id] != old[id] || theirs[id] == nil)
            merged.folders.append(Folder(id: id, name: (isMine ? mine[id] : theirs[id])!))
        }
        for meeting in Set(local.meetings.keys).union(remote.meetings.keys) {
            let (mine, theirs) = (local.meetings[meeting], remote.meetings[meeting])
            merged.meetings[meeting] = mine != base.meetings[meeting] || (theirs == nil && !remoteIsWhole) ? mine : theirs
        }
        return merged.normalized()
    }

    /// Takes over what `sent` says wherever `remote` says the same: that has arrived.
    mutating func adopt(_ sent: MeetingFolders, whereAlsoIn remote: MeetingFolders) {
        for folder in sent.folders where remote.folders.contains(folder) {
            folders.removeAll { $0.id == folder.id }
            folders.append(folder)
        }
        for (meeting, folder) in sent.meetings where remote.meetings[meeting] == folder { meetings[meeting] = folder }
        for meeting in meetings.keys where sent.meetings[meeting] == nil && remote.meetings[meeting] == nil { meetings[meeting] = nil }
    }

    /// As if the bucket had this meeting where `folders` has it, so that taking it out there counts as a
    /// change.
    mutating func adoptPlace(of meeting: String, from folders: MeetingFolders) { meetings[meeting] = folders.meetings[meeting] }

    /// Forgets where these meetings were.
    func without(_ meetings: some Collection<String>) -> MeetingFolders {
        var copy = self
        meetings.forEach { copy.meetings[$0] = nil }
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
public struct MeetingFolderStore {
    static let fileName = "folders.json"
    static let brokenFileName = "folders.json.broken"

    public static var defaultDirectory: URL { AppEdition.current.dataDirectory }

    let directory: URL
    var file: URL { directory.appendingPathComponent(Self.fileName) }

    public init(directory: URL = Self.defaultDirectory) {
        self.directory = directory
    }

    public func load() -> MeetingFolders { read() ?? MeetingFolders() }

    /// nil when there is no file, or none that this version can read.
    func read() -> MeetingFolders? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        if let folders = try? JSONDecoder().decode(MeetingFolders.self, from: data),
           folders.version == MeetingFolders.currentVersion {
            return folders.normalized()
        }
        log.error("folders.json is unreadable; moved aside to \(Self.brokenFileName, privacy: .public)")
        let broken = directory.appendingPathComponent(Self.brokenFileName)
        try? FileManager.default.removeItem(at: broken)
        try? FileManager.default.moveItem(at: file, to: broken)
        return nil
    }

    public func save(_ folders: MeetingFolders) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try MeetingStore.writeAtomically(try encoder.encode(folders), named: Self.fileName, in: directory)
    }
}
