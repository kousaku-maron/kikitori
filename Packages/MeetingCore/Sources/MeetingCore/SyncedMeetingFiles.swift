import Foundation
import KikitoriR2

/// The meeting folders on this Mac as the sync sees them. Next to them, in `r2-base/`, it keeps what a
/// meeting was before this Mac changed it, the changes that the app is just putting in place, and which
/// meetings were deleted.
struct SyncedMeetingFiles: Sendable {
    static let directoryName = "r2-base"

    /// New files of one meeting together with what they mean for the sync. It is first written in
    /// full, so that a quit in the middle leaves either nothing or something to finish.
    struct Change: Codable {
        var id: String
        /// What this Mac and the bucket have in common now.
        var meeting: R2SharedState.Meeting
        var isCopy: Bool
        /// Whether this Mac has changes on top of that, and `base/` what is below them.
        var isPending: Bool
        /// The MD5 of the files that are replaced.
        var old: [String: String] = [:]
    }

    let root: URL
    private let bases: URL
    private let sent: URL
    private let aside: URL
    private let changes: URL
    private let deletions: URL

    init(root: URL, directory: URL) {
        self.root = root
        let own = directory.appendingPathComponent(Self.directoryName, isDirectory: true)
        bases = own.appendingPathComponent("meetings", isDirectory: true)
        sent = own.appendingPathComponent("sent", isDirectory: true)
        aside = own.appendingPathComponent("aside", isDirectory: true)
        changes = own.appendingPathComponent("changes", isDirectory: true)
        deletions = own.appendingPathComponent("deleted", isDirectory: true)
    }

    func folder(of id: String) -> URL { root.appendingPathComponent(id, isDirectory: true) }

    /// The meetings with a folder here, in any state.
    var ids: Set<String> { Set(names(in: root).filter(R2Layout.isMeetingID)) }

    func hasFolder(_ id: String) -> Bool { FileManager.default.fileExists(atPath: folder(of: id).path) }

    func record(of id: String) -> MeetingRecord? { try? MeetingStore.readRecord(in: folder(of: id)) }

    /// nil for a meeting without a folder.
    func read(_ id: String) throws -> SyncedFiles? { try contents(of: folder(of: id)) }

    // MARK: - What a meeting was before it was changed

    func base(of id: String) throws -> SyncedFiles? { try contents(of: bases.appendingPathComponent(id, isDirectory: true)) }

    func setBase(_ files: SyncedFiles?, of id: String) throws { try set(files, at: bases.appendingPathComponent(id, isDirectory: true)) }

    /// Remembers that the bucket has everything of `local` once it has the files with these ETags.
    func willSend(_ local: SyncedFiles, as etags: [String: String], of id: String) throws { try add(local, as: etags, of: id, to: sent) }

    /// What this Mac had when it sent the files with these ETags, for the ones that it did send.
    func sent(of id: String, as etags: [String: String]) throws -> SyncedFiles { try found(etags, of: id, in: sent) }

    /// Keeps a base for the day that this Mac comes back to the bucket that has these files.
    func setAside(_ files: SyncedFiles, of id: String) throws { try add(files, as: files.mapValues(\.md5), of: id, to: aside) }

    /// nil when a file is missing.
    func aside(of id: String, as etags: [String: String]) -> SyncedFiles? {
        guard !etags.isEmpty, let files = try? found(etags, of: id, in: aside), files.count == etags.count else { return nil }
        return files
    }

    private func add(_ files: SyncedFiles, as etags: [String: String], of id: String, to parent: URL) throws {
        let folder = parent.appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, etag) in etags { if let data = files[name] { try MeetingStore.writeAtomically(data, named: "\(etag)-\(name)", in: folder) } }
    }

    private func found(_ etags: [String: String], of id: String, in parent: URL) throws -> SyncedFiles {
        let folder = parent.appendingPathComponent(id, isDirectory: true)
        // They come from the bucket, and are about to be the name of a file.
        return try etags.filter { $0.value.wholeMatch(of: #/[0-9a-f]{32}/#) != nil }.reduce(into: [:]) { files, tag in
            let file = folder.appendingPathComponent("\(tag.value)-\(tag.key)")
            if FileManager.default.fileExists(atPath: file.path) { files[tag.key] = try Data(contentsOf: file) }
        }
    }

    func forgetSent(_ id: String) throws { try remove(sent.appendingPathComponent(id, isDirectory: true)) }

    /// The meeting is gone, and so is all that was kept of it.
    func forgetCopies(of id: String) {
        for parent in [bases, sent, aside, changes] { try? remove(parent.appendingPathComponent(id, isDirectory: true)) }
    }

    /// Removes what a quit kept from being removed.
    func keepOnly(bases kept: Set<String>, sent keptSent: Set<String>, aside keptAside: Set<String>) {
        for (parent, kept) in [(bases, kept), (sent, keptSent), (aside, keptAside)] {
            for name in names(in: parent) where !kept.contains(name) { try? remove(parent.appendingPathComponent(name)) }
        }
    }

    private func set(_ files: SyncedFiles?, at folder: URL) throws {
        guard let files else { return try remove(folder) }
        try put(files, extra: [:], at: folder)
    }


    /// The meetings with a base, which are the ones that this Mac has changed.
    var basesHere: Set<String> { Set(names(in: bases).filter(R2Layout.isMeetingID)) }

    // MARK: - What was deleted

    /// The meetings deleted on all Macs, whichever bucket they were in. One file each, so that nothing
    /// that happens to r2-sync.json brings a meeting back.
    var deletedMeetings: Set<String> { Set(names(in: deletions).compactMap { R2Layout.markedMeeting(key: R2Layout.deletedPrefix + $0) }) }

    func mark(of id: String) -> R2DeletionMark? {
        (try? Data(contentsOf: markFile(id))).flatMap { try? R2JSON.makeDecoder().decode(R2DeletionMark.self, from: $0) }
    }

    func keep(_ mark: R2DeletionMark) throws {
        try FileManager.default.createDirectory(at: deletions, withIntermediateDirectories: true)
        try MeetingStore.writeAtomically(try R2JSON.makeEncoder().encode(mark), named: markFile(mark.id).lastPathComponent, in: deletions)
    }

    func forgetMark(of id: String) { try? remove(markFile(id)) }

    private func markFile(_ id: String) -> URL { deletions.appendingPathComponent("\(id).json") }

    // MARK: - Changes

    /// Writes down what `apply` will do to `current`.
    func plan(_ change: Change, files: SyncedFiles, over current: SyncedFiles?, base: SyncedFiles?) throws {
        var change = change
        for name in files.keys { change.old[name] = current?[name]?.md5 }
        var all = files.reduce(into: [:]) { $0["new-" + $1.key] = $1.value }
        for (name, data) in base ?? [:] { all["base-" + name] = data }
        try put([:], extra: all.merging(["change.json": try R2JSON.makeEncoder().encode(change)]) { $1 },
                at: changes.appendingPathComponent(change.id, isDirectory: true))
    }

    func planned(_ id: String) -> Change? {
        guard let data = try? Data(contentsOf: changes.appendingPathComponent(id, isDirectory: true).appendingPathComponent("change.json")),
              let change = try? R2JSON.makeDecoder().decode(Change.self, from: data), change.id == id else { return nil }
        return change
    }

    /// Puts the new files in place, meeting.json last. Doing it again does no harm. nil when there is
    /// nothing to do, or the user has changed the meeting since.
    func apply(_ id: String) throws -> Change? {
        guard let change = planned(id) else { return nil }
        let plan = changes.appendingPathComponent(id, isDirectory: true)
        let folder = folder(of: id)
        let current = try contents(of: folder)
        let (new, record) = (try contents(of: plan, prefix: "new-") ?? [:], MeetingStore.recordFileName)
        guard new.allSatisfy({ name, data in current?[name] == data || current?[name]?.md5 == change.old[name] }) else { return nil }
        if current == nil {
            try put(new, extra: [:], at: folder)
        } else {
            for (name, data) in new.sorted(by: { $0.key != record && $1.key == record }) {
                try MeetingStore.writeAtomically(data, named: name, in: folder)
            }
        }
        try setBase(change.isPending ? contents(of: plan, prefix: "base-") : nil, of: id)
        return change
    }

    /// The changes that a quit has cut off.
    var plannedChanges: [String] { names(in: changes).filter(R2Layout.isMeetingID) }
    /// Once r2-sync.json has the change too.
    func forgetPlan(_ id: String) { try? remove(changes.appendingPathComponent(id)) }

    // MARK: - The same ID for two recordings

    /// Gives a meeting of this Mac another ID. meeting.json goes first, and `cleanUp` does the rest
    /// if the app quits right after it.
    func move(_ id: String, to new: String) throws {
        let folder = folder(of: id)
        for (name, field) in [(MeetingStore.transcriptFileName, "meetingId"), (MeetingStore.recordFileName, "id")] {
            let file = folder.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: file), var json = JSONValue.parse(data) else { continue }
            json[field] = .string(new)
            try MeetingStore.writeAtomically(try MeetingStore.encoded(json), named: name, in: folder)
        }
        try FileManager.default.moveItem(at: folder, to: self.folder(of: new))
    }

    /// At launch, what a quit has left half done.
    func cleanUp() {
        for folder in [root, changes] {
            for name in names(in: folder) where name.hasPrefix(".") && name.hasSuffix(".tmp") { try? remove(folder.appendingPathComponent(name)) }
        }
        for id in ids {
            guard let new = record(of: id)?.id, new != id, new.hasPrefix(id + "-"), R2Layout.isMeetingID(new),
                  !FileManager.default.fileExists(atPath: folder(of: new).path) else { continue }
            try? move(id, to: new)
        }
    }

    // MARK: - Files

    private func contents(of folder: URL, prefix: String = "") throws -> SyncedFiles? {
        guard FileManager.default.fileExists(atPath: folder.path) else { return nil }
        return try R2Layout.syncedMeetingFiles.reduce(into: [:]) { files, name in
            let file = folder.appendingPathComponent(prefix + name)
            // A file that is there but cannot be read must not look like one that is missing.
            guard FileManager.default.fileExists(atPath: file.path) else { return }
            do { files[name] = try Data(contentsOf: file) } catch { throw MeetingSyncError.unreadable(folder.lastPathComponent) }
        }
    }

    private func names(in folder: URL) -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] }

    private func remove(_ item: URL) throws {
        if FileManager.default.fileExists(atPath: item.path) { try FileManager.default.removeItem(at: item) }
    }

    /// The folder appears with everything in it.
    private func put(_ files: SyncedFiles, extra: [String: Data], at folder: URL) throws {
        let parent = folder.deletingLastPathComponent()
        let temporary = parent.appendingPathComponent(".\(folder.lastPathComponent).\(UUID().uuidString).tmp", isDirectory: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        do {
            #if DEBUG
            try MeetingStore.beforeWrite?()
            #endif
            for (name, data) in files.merging(extra, uniquingKeysWith: { $1 }) { try data.write(to: temporary.appendingPathComponent(name)) }
            if FileManager.default.fileExists(atPath: folder.path) {
                // The two change places at once, so there is no moment without either.
                guard swapPlaces(temporary.path, folder.path) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
                try remove(temporary)
            } else {
                try FileManager.default.moveItem(at: temporary, to: folder)
            }
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
    }
}

private func swapPlaces(_ a: String, _ b: String) -> CInt {
    #if canImport(Darwin)
    return renamex_np(a, b, UInt32(RENAME_SWAP))
    #else
    // Not at once, which nobody sees in a test.
    let aside = a + ".aside"
    return rename(a, aside) == 0 && rename(b, a) == 0 && rename(aside, b) == 0 ? 0 : -1
    #endif
}

extension Data {
    /// What S3 calls the ETag of a file that was sent in one piece.
    public var md5: String { R2Crypto.md5Hex(self) }
}
