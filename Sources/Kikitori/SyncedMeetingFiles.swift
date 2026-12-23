import CryptoKit
import Foundation
import KikitoriR2

/// The meeting folders on this Mac as the sync sees them. Next to them, in `r2-base/`, it keeps what a
/// meeting was before this Mac changed it, and the changes that the app is just putting in place.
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
    }

    let root: URL
    private let bases: URL
    private let sent: URL
    private let changes: URL

    init(root: URL, directory: URL) {
        self.root = root
        let own = directory.appendingPathComponent(Self.directoryName, isDirectory: true)
        bases = own.appendingPathComponent("meetings", isDirectory: true)
        sent = own.appendingPathComponent("sent", isDirectory: true)
        changes = own.appendingPathComponent("changes", isDirectory: true)
    }

    func folder(of id: String) -> URL { root.appendingPathComponent(id, isDirectory: true) }

    /// The meetings with a folder here, in any state.
    var ids: Set<String> { Set(names(in: root).filter(R2Layout.isMeetingID)) }

    func record(of id: String) -> MeetingRecord? { try? MeetingStore.readRecord(in: folder(of: id)) }

    /// nil for a meeting without a folder.
    func read(_ id: String) throws -> SyncedFiles? { try contents(of: folder(of: id)) }

    // MARK: - What a meeting was before it was changed

    func base(of id: String) throws -> SyncedFiles? { try contents(of: bases.appendingPathComponent(id, isDirectory: true)) }

    func setBase(_ files: SyncedFiles?, of id: String) throws { try set(files, at: bases.appendingPathComponent(id, isDirectory: true)) }

    /// Remembers that the bucket has everything of `local` once it has the files with these ETags.
    func willSend(_ local: SyncedFiles, as etags: [String: String], of id: String) throws {
        let folder = sent.appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, etag) in etags { if let data = local[name] { try MeetingStore.writeAtomically(data, named: "\(etag)-\(name)", in: folder) } }
    }

    /// What this Mac had when it sent the files with these ETags, for the ones that it did send.
    func sent(of id: String, as etags: [String: String]) throws -> SyncedFiles {
        let folder = sent.appendingPathComponent(id, isDirectory: true)
        // They come from the bucket, and are about to be the name of a file.
        return try etags.filter { $0.value.wholeMatch(of: #/[0-9a-f]{32}/#) != nil }.reduce(into: [:]) { files, tag in
            let file = folder.appendingPathComponent("\(tag.value)-\(tag.key)")
            if FileManager.default.fileExists(atPath: file.path) { files[tag.key] = try Data(contentsOf: file) }
        }
    }

    func forgetSent(_ id: String) throws { try remove(sent.appendingPathComponent(id, isDirectory: true)) }

    /// Removes what a quit kept from being removed.
    func keepOnly(bases kept: Set<String>, sent keptSent: Set<String>) {
        for (parent, kept) in [(bases, kept), (sent, keptSent)] {
            for name in names(in: parent) where !kept.contains(name) { try? remove(parent.appendingPathComponent(name)) }
        }
    }

    private func set(_ files: SyncedFiles?, at folder: URL) throws {
        guard let files else { return try remove(folder) }
        try put(files, extra: [:], at: folder)
    }

    /// The bases say nothing about another bucket.
    func forgetAll() throws {
        for item in [bases, sent, changes] { try remove(item) }
    }

    // MARK: - Changes

    /// Writes down what `apply` will do.
    func plan(_ change: Change, files: SyncedFiles, base: SyncedFiles?) throws {
        var all = files.reduce(into: [:]) { $0["new-" + $1.key] = $1.value }
        for (name, data) in base ?? [:] { all["base-" + name] = data }
        try put([:], extra: all.merging(["change.json": try R2JSON.makeEncoder().encode(change)]) { $1 },
                at: changes.appendingPathComponent(change.id, isDirectory: true))
    }

    /// Puts the new files in place, meeting.json last. Doing it again does no harm.
    func apply(_ id: String) throws -> Change? {
        let plan = changes.appendingPathComponent(id, isDirectory: true)
        guard let data = try? Data(contentsOf: plan.appendingPathComponent("change.json")),
              let change = try? R2JSON.makeDecoder().decode(Change.self, from: data), change.id == id else { return nil }
        let folder = folder(of: id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let (new, record) = (try contents(of: plan, prefix: "new-") ?? [:], MeetingStore.recordFileName)
        for (name, data) in new.sorted(by: { $0.key != record && $1.key == record }) {
            try MeetingStore.writeAtomically(data, named: name, in: folder)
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
        for name in names(in: changes) where name.hasPrefix(".") { try? remove(changes.appendingPathComponent(name)) }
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
            if FileManager.default.fileExists(atPath: file.path) { files[name] = try Data(contentsOf: file) }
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
            MeetingStore.beforeWrite?()
            #endif
            for (name, data) in files.merging(extra, uniquingKeysWith: { $1 }) { try data.write(to: temporary.appendingPathComponent(name)) }
            if FileManager.default.fileExists(atPath: folder.path) {
                // The two change places at once, so there is no moment without either.
                guard renamex_np(temporary.path, folder.path, UInt32(RENAME_SWAP)) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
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

extension Data {
    /// What S3 calls the ETag of a file that was sent in one piece.
    var md5: String { R2Crypto.hex(Array(Insecure.MD5.hash(data: self))) }
}
