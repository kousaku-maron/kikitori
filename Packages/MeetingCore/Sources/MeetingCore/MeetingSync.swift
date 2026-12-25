import Foundation
import KikitoriR2

/// What the sync needs of the library.
@MainActor
public protocol MeetingSyncTarget: AnyObject {
    /// Whether the meeting is being recorded, transcribed, or exported, so that its files must stay.
    func isBusy(_ id: String) -> Bool
    /// These meetings came, changed, or went because of another Mac.
    func meetingsChanged(_ ids: Set<String>)
    func foldersChanged(_ folders: MeetingFolders)
}

/// Which Mac recorded a meeting. Only that one has the audio.
public enum MeetingRecorder: Equatable {
    case thisMac
    /// `isCopy` when the meeting came here through the bucket.
    case other(name: String?, isCopy: Bool)

    public var isCopy: Bool { if case .other(_, true) = self { true } else { false } }

    /// nil for this Mac.
    public var label: String? {
        switch self {
        case .thisMac: nil
        case .other(let name?, _): "録音した Mac：\(name)"
        case .other(nil, _): "ほかの Mac で録音"
        }
    }
}

/// Brings this Mac and the bucket in step (docs/r2-sync.md). The files of the meetings are what counts;
/// index.json only lists them. Every write names the version it replaces, so that no Mac undoes what it
/// has not seen, and every step can be done again after a quit.
@MainActor
public final class MeetingSync {
    /// How long files may differ from index.json before another Mac than their writer sets it right.
    static let patience: TimeInterval = 600
    static let fullCheckInterval: TimeInterval = 86_400
    private static let attempts = 8

    public private(set) var state: R2SyncQueueState { didSet { stateChanged(state) } }
    public var stateChanged: (R2SyncQueueState) -> Void = { _ in }
    public weak var target: MeetingSyncTarget?
    /// The bucket has this now, and its index.json says so: what this Mac changed since the last time,
    /// if anything, and all that is there.
    public var published: (R2Publication, BucketContents) -> Void = { _, _ in }
    /// These are in the bucket as another Mac left them, or as they have long been.
    public var learned: ([PublishedMeeting]) -> Void = { _ in }
    /// Another Mac deleted these.
    public var forgotten: ([String]) -> Void = { _ in }

    private let remote: R2RemoteStorage
    private let store: R2SyncQueueStore
    private let files: SyncedMeetingFiles
    private let folderStore: MeetingFolderStore
    private let mac: MacIdentity
    private let macName: () -> String
    private let now: () -> Date
    private let pause: (TimeInterval) async -> Void
    private let downloadsAtOnce: Int

    /// The meetings deleted on all Macs. The bucket has a mark for each, or gets one with the next sync.
    public private(set) var deletedMeetings: Set<String>
    /// The changes on disk that r2-sync.json does not have yet.
    private var plans: [String] = []
    /// What meetings were before a change, for the ones that did not fit on the disk.
    private var unkeptBases: [String: SyncedFiles] = [:]
    /// The new lines for index.json, and the ones that they were made from.
    private var updates: [String: (old: R2MeetingSummary?, new: R2MeetingSummary)] = [:]
    /// Whether everything that index.json lists is here.
    private var isSettled = true
    /// Whether something came up that only another look at everything can handle.
    private var mustLookAgain = false
    private var changedHere: Set<String> = []
    /// The meetings that were deleted here only, while they may have been on their way to the bucket.
    private var goneHere: Set<String> = []
    /// Why some meetings had to be left out, if any were.
    private var problem: MeetingSyncError?

    public init(remote: R2RemoteStorage, store: R2SyncQueueStore, meetingsRoot: URL, folderStore: MeetingFolderStore,
         mac: MacIdentity, macName: @escaping () -> String, now: @escaping () -> Date,
         downloadsAtOnce: Int = 6, pause: @escaping (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }) {
        (self.remote, self.store, self.folderStore, self.mac, self.macName) = (remote, store, folderStore, mac, macName)
        (self.now, self.downloadsAtOnce, self.pause) = (now, downloadsAtOnce, pause)
        files = SyncedMeetingFiles(root: meetingsRoot, directory: store.directory)
        state = store.load()
        deletedMeetings = files.deletedMeetings
        finishCutOffChanges()
    }

    // MARK: - What happens on this Mac

    /// Call it before a change to the files of a meeting.
    public func willChange(_ id: String) {
        if !state.pendingUpserts.contains(id) {
            let current = try? files.read(id)
            // Without an earlier version in the bucket there is nothing to compare with.
            let base = state.shared.meetings[id] == nil ? nil : current
            do {
                try setAside(current, of: id)
                try files.setBase(base, of: id)
            } catch {
                log.error("the state before a change was not kept: \(String(describing: error), privacy: .public)")
                unkeptBases[id] = base
            }
        }
        changed(id)
    }

    public func changed(_ id: String) {
        // One that was deleted and is there again was put back.
        if state.pendingDeletes.contains(id) { return keeps(id) }
        update { $0.enqueueUpsert(id) }
    }

    /// Whether the other Macs may have the meeting, so that a deletion here is one there.
    public func isShared(_ id: String) -> Bool {
        if isCopy(id) || ([state.shared] + state.others.values).contains(where: { $0.meetings[id] != nil || $0.sending[id] != nil }) { return true }
        // A version up to 0.10 did not keep which ones it had sent, and a broken file does not tell.
        return state.shared.lastFullCheck == nil && state.others.isEmpty && (state.lastSyncedAt != nil || state.wasLost)
    }

    /// Call it before the folder of the meeting goes. When it fails, the folder must stay: the meeting
    /// would come back. A meeting that this Mac never shared goes from here only while the sync is off.
    public func willDelete(_ id: String, isOn: Bool) throws {
        guard isOn || isShared(id) else {
            goneHere.insert(id)
            return update { state in state.pendingUpserts.removeAll { $0 == id } }
        }
        try files.keep(R2DeletionMark(id: id, deletedAt: wholeSeconds, endedAt: files.record(of: id)?.endedAt))
        deletedMeetings.insert(id)
        update { $0.enqueueDelete(id) }
    }

    public func didDelete(_ id: String) {
        // Nothing of what was said stays here.
        files.forgetCopies(of: id)
        unkeptBases[id] = nil
        if state.deleting.contains(id) { update { $0.deleting.remove(id) } }
    }

    /// The folder could not be deleted after all, or is there again.
    public func keeps(_ id: String) {
        forgetDeletion(id)
        update { $0.enqueueUpsert(id) }
    }

    public func foldersChanged() { update { $0.enqueueFoldersChanged() } }

    /// As times are in the files.
    private var wholeSeconds: Date { Date(timeIntervalSince1970: now().timeIntervalSince1970.rounded(.down)) }

    private func forgetDeletion(_ id: String) {
        files.forgetMark(of: id)
        deletedMeetings.remove(id)
        state.pendingDeletes.removeAll { $0 == id }
        state.deleting.remove(id)
    }

    public func recorder(of record: MeetingRecord) -> MeetingRecorder {
        let (id, isCopy) = (record.recordedBy ?? state.shared.meetings[record.id]?.recordedBy, isCopy(record.id))
        if id == mac.id || (id == nil && !isCopy) { return .thisMac }
        return .other(name: id.flatMap { state.shared.macs[$0] }, isCopy: isCopy)
    }

    /// The other Macs read the name in index.json.
    public func macRenamed() { update { $0.indexDirty = true } }

    private func isCopy(_ id: String) -> Bool { state.shared.copies.contains(id) }

    /// `reason` is what the user reads.
    public func failed(_ reason: String) { update { $0.lastError = reason } }
    public func forgetError() { if state.lastError != nil { update { $0.lastError = nil } } }

    private func update(_ change: (inout R2SyncQueueState) -> Void) {
        change(&state)
        save()
    }

    private func save() {
        guard store.save(state) else { return }
        for (id, base) in unkeptBases where (try? files.setBase(base, of: id)) != nil { unkeptBases[id] = nil }
        for id in plans {
            files.forgetPlan(id)
            if !sentAnywhere.contains(id) { try? files.forgetSent(id) }
            if !state.pendingUpserts.contains(id) { try? files.setBase(nil, of: id) }
        }
        plans = []
    }

    /// The meetings of which this Mac does not know yet what arrived, in this bucket or another.
    private var sentAnywhere: Set<String> {
        state.others.values.reduce(into: Set(state.shared.sending.keys)) { $0.formUnion($1.sending.keys) }.subtracting(deletedMeetings)
    }

    private var setAsideAnywhere: Set<String> {
        state.others.values.reduce(into: Set(state.pendingUpserts)) { $0.formUnion($1.meetings.keys) }.subtracting(deletedMeetings)
    }

    /// Before `files` are replaced here: another bucket may have just these.
    private func setAside(_ files: SyncedFiles?, of id: String) throws {
        guard let files, !state.others.isEmpty else { return }
        let etags = files.mapValues(\.md5)
        if state.others.values.contains(where: { $0.meetings[id]?.etags == etags }) { try self.files.setAside(files, of: id) }
    }

    private func finishCutOffChanges() {
        let before = state
        files.cleanUp()
        if state.shared.bucket == nil {
            // Before the first sync, and also when r2-sync.json was lost: a base tells of a change.
            for id in files.basesHere where files.hasFolder(id) { state.enqueueUpsert(id) }
            // Version 0.10 kept a deletion also when it never synced.
            state.pendingDeletes = state.pendingDeletes.filter { deletedMeetings.contains($0) || (state.lastSyncedAt != nil && !files.hasFolder($0)) }
        }
        try? finishPlans()
        // The user has confirmed these already.
        for id in state.deleting where deletedMeetings.contains(id) && files.hasFolder(id) { try? MeetingStore.delete(files.folder(of: id)) }
        // A base without a note of the change: the note did not fit on the disk, or the change is sent.
        for id in files.basesHere.subtracting(state.pendingUpserts) {
            guard let known = state.shared.meetings[id], (try? files.base(of: id))?.mapValues(\.md5) == known.etags,
                  Self.differ(try? files.read(id), from: known) else { continue }
            state.enqueueUpsert(id)
        }
        state.deleting = state.deleting.filter { deletedMeetings.contains($0) && files.hasFolder($0) }
        // A file that is gone or broken does not mean that the user deleted the folders.
        if let known = state.shared.folders, folderStore.read() == nil { try? folderStore.save(known) }
        _ = try? writeFolders()
        // A change of which the note did not fit on the disk.
        if let known = state.shared.folders, let here = folderStore.read(), here != known, !state.foldersDirty { state.enqueueFoldersChanged() }
        if state != before || !plans.isEmpty { save() }
        files.keepOnly(bases: Set(state.pendingUpserts), sent: sentAnywhere, aside: setAsideAnywhere)
    }

    /// What was cut off by a quit or did not fit on the disk, so that the files of a meeting belong together.
    private func finishPlans() throws {
        for id in files.plannedChanges where !plans.contains(id) && !isBusy(id) {
            if deletedMeetings.contains(id) { files.forgetPlan(id); continue }
            // The user may have changed the meeting since. It is a copy all the same.
            let isCopy = files.planned(id)?.isCopy == true && files.hasFolder(id)
            if let change = try files.apply(id) { note(change); continue }
            if isCopy { state.shared.copies.insert(id) }
            plans.append(id)
        }
    }

    /// Puts what the other Macs changed into folders.json, on top of what was there when it was made.
    private func writeFolders() throws -> MeetingFolders? {
        guard let due = state.shared.foldersToWrite else { return nil }
        let current = folderStore.read() ?? due.old
        let new = current == due.old ? due.new : MeetingFolders.merged(base: due.old, local: current, remote: due.new, remoteIsWhole: true)
        if new != current { try folderStore.save(new) }
        update {
            $0.shared.foldersToWrite = nil
            if new != due.new { $0.enqueueFoldersChanged() }
        }
        return new
    }

    // MARK: - One sync

    private struct Bucket {
        let remote: R2RemoteStorage
        let config: R2ConnectionConfig

        func list(_ prefix: String) async throws -> [R2ObjectSummary] { try await remote.listAllObjects(config: config, prefix: prefix) }

        func get(_ key: String, unless etag: String? = nil, largest: Int = R2Layout.largestFile) async throws -> R2Reading {
            try await remote.getObject(config: config, key: key, unlessETag: etag, largest: largest)
        }

        func put(_ data: Data, at key: String, over etag: String?) async throws -> String {
            try await remote.putObject(config: config, key: key, data: data, contentType: R2Layout.contentType(for: key),
                                       condition: etag.map(R2WriteCondition.has) ?? .isAbsent)
        }

        /// nil when there is none, or none that this version can read.
        func mark(of id: String) async throws -> R2DeletionMark? {
            guard case .found(let object) = try await get(R2Layout.markKey(id: id)),
                  let mark = try? R2JSON.makeDecoder().decode(R2DeletionMark.self, from: object.data),
                  mark.version == R2DeletionMark.currentVersion, mark.id == id else { return nil }
            return mark
        }

        func delete(_ key: String) async throws { try await remote.deleteObject(config: config, key: key) }

        /// The ETags of the files of each meeting.
        func meetings(_ prefix: String = R2Layout.meetingsPrefix) async throws -> [String: [String: String]] {
            try await list(prefix).reduce(into: [:]) { found, object in
                guard let (id, name) = R2Layout.meetingFile(key: object.key) else { return }
                guard let etag = object.etag else { throw R2Error.invalidResponse("一覧に ETag がありません") }
                found[id, default: [:]][name] = etag
            }
        }

        func files(of id: String) async throws -> [String: String] { try await meetings(R2Layout.meetingPrefix(id: id))[id] ?? [:] }

        func deleteFiles(of id: String) async throws {
            // Whatever is there, also what this version does not know.
            for object in try await list(R2Layout.meetingPrefix(id: id)) { try await delete(object.key) }
        }
    }

    /// `isFull` also looks for what index.json cannot tell.
    public func run(_ config: R2ConnectionConfig, isFull: Bool) async throws {
        try await useBucket("\(config.endpointURL?.absoluteString ?? "")/\(config.bucket)")
        let bucket = Bucket(remote: remote, config: config)
        var isFull = isFull || state.shared.lastFullCheck.map { isOver(Self.fullCheckInterval, since: $0) } ?? true
            || state.shared.unsettled.values.contains { isOver(Self.patience, since: $0.since) }
        updates = [:]
        goneHere = []
        defer { save() }
        try finishPlans()
        for attempt in 0..<Self.attempts {
            if attempt > 0 { await pause(Double(attempt) * 0.5) }
            if try await pass(bucket, isFull: &isFull) {
                state.lastSyncedAt = now()
                state.lastError = problem?.description
                state.wasLost = false
                files.keepOnly(bases: Set(state.pendingUpserts), sent: sentAnywhere, aside: setAsideAnywhere)
                return
            }
        }
        throw R2Error.changedMeanwhile
    }

    /// A clock that was ahead must not hold anything back until that time has come.
    private func isOver(_ interval: TimeInterval, since start: Date) -> Bool { abs(now().timeIntervalSince(start)) >= interval }

    /// What is known about one bucket does not hold for another, except what was deleted. It is kept
    /// for the day that this Mac comes back to it.
    private func useBucket(_ name: String) async throws {
        guard let last = state.shared.bucket else {
            // What a quit during the very first sync left is of this bucket too.
            return update { $0.shared.bucket = name }
        }
        guard last != name else { return }
        // What was changed here while the other bucket was in use is news for this one.
        let known = state.others[name]?.meetings ?? [:]
        let changed = await Self.changed(since: known, in: files)
        // A base holds only where it is also what this bucket had. The others are for the day that
        // this Mac comes back to where they hold.
        for id in Set(state.pendingUpserts).union(changed) {
            let base = try? unkeptBases[id] ?? files.base(of: id)
            if let base, base.mapValues(\.md5) == known[id]?.etags { continue }
            if let base { try files.setAside(base, of: id) }
            try files.setBase(nil, of: id)
            unkeptBases[id] = nil
        }
        update { state in
            let old = state.shared
            var new = state.others.removeValue(forKey: name) ?? R2SharedState()
            (new.bucket, new.indexEtag, new.lastFullCheck) = (name, nil, nil)
            (new.unsettled, new.refused) = ([:], [:])
            (new.copies, new.foldersToWrite) = (old.copies, old.foldersToWrite)
            new.macs.merge(old.macs) { $1 }
            state.others[last] = old
            state.shared = new
            state.enqueueFoldersChanged()
        }
        for id in changed where !deletedMeetings.contains(id) { self.changed(id) }
    }

    private nonisolated static func changed(since known: [String: R2SharedState.Meeting], in files: SyncedMeetingFiles) async -> [String] {
        known.keys.filter { id in differ(try? files.read(id), from: known[id]) }
    }

    /// Whether the files are not the ones that the bucket was last known to have.
    private nonisolated static func differ(_ files: SyncedFiles?, from known: R2SharedState.Meeting?) -> Bool {
        guard let files, let known else { return false }
        // An ETag of another length is not the MD5 of the file.
        return files.contains { name, data in known.etags[name].map { $0.count == 32 && $0 != data.md5 } ?? true }
    }

    /// Goes once through everything. False when another Mac wrote index.json in the meantime.
    private func pass(_ bucket: Bucket, isFull: inout Bool) async throws -> Bool {
        (isSettled, mustLookAgain, problem) = (true, false, nil)
        let mustRead = isFull || state.hasPendingWork || state.unindexed != nil || !deletedMeetings.isSubset(of: state.shared.marked)
        let reading = try await bucket.get(R2Layout.indexKey, unless: mustRead ? nil : state.shared.indexEtag, largest: R2Layout.largestIndex)
        var (index, etag): (R2Index, String?)
        switch reading {
        case .unchanged:
            try await removeMarkedMeetings(bucket)
            return finished(etag: state.shared.indexEtag)
        case .missing:
            (index, etag, isFull) = (R2Index(updatedAt: now(), folders: [], meetings: []), nil, true)
        case .found(let object):
            etag = object.etag
            if let read = try await Self.decodeIndex(object.data) {
                index = read
            } else {
                // It can be made again from the files.
                (index, isFull) = (R2Index(updatedAt: now(), folders: [], meetings: []), true)
            }
        }
        let read = index
        var listed = isFull || index.meetings.filter({ $0.etags == nil }).count > 3 ? try await bucket.meetings() : nil

        // After the files: whoever deletes a meeting writes the mark first.
        if isFull || etag != state.shared.indexEtag || mustRead {
            var marked = Set(try await bucket.list(R2Layout.deletedPrefix).compactMap { R2Layout.markedMeeting(key: $0.key) })
            let new = marked.subtracting(state.shared.marked)
            if new.count > 3, listed == nil { listed = try await bucket.meetings() }
            let (here, inList) = (files.ids, Set(index.meetings.map(\.id)))
            for id in new.union(marked.intersection(inList)).subtracting(deletedMeetings).sorted() where here.contains(id) || inList.contains(id) || listed?[id] != nil {
                // One that says nothing deletes nothing.
                guard let mark = try await bucket.mark(of: id) else { marked.remove(id); continue }
                // Deleted here too meanwhile. Two marks tell that the other Mac was first.
                if deletedMeetings.contains(id) { continue }
                try files.keep(mark)
                deletedMeetings.insert(id)
            }
            for id in new.union(marked.intersection(inList)).intersection(marked).sorted() where listed.map({ $0[id] != nil }) ?? true {
                try await bucket.deleteFiles(of: id)
            }
            // Whatever is left of them in the bucket is gone.
            if marked != state.shared.marked { update { $0.shared.marked = marked } }
        }
        try await sendDeletions(bucket, index: index)
        try await removeMarkedMeetings(bucket)

        try await syncMeetings(bucket, index: index, listed: listed, isFull: isFull)
        try await syncFolders(bucket)

        let unmarked = unmarkedDeletions
        bring(&index, without: Set(unmarked))
        let isNew = index != read || etag == nil || state.unindexed?.deleted.isEmpty == false
        if isNew {
            index.updatedAt = now()
            update { $0.indexDirty = true }
            do {
                etag = try await bucket.put(try await Self.encode(index), at: R2Layout.indexKey, over: etag)
            } catch R2Error.changedMeanwhile {
                return false
            } catch R2Error.s3Error(status: 429, _) {
                return false
            }
        }
        if isFull { state.shared.lastFullCheck = now() }
        for id in unmarked { state.completeDelete(id, isFirst: read.meetings.contains { $0.id == id }) }
        tellPublished(index)
        return finished(etag: etag)
    }

    private func finished(etag: String?) -> Bool {
        state.shared.indexEtag = isSettled ? etag : nil
        state.indexDirty = false
        return !mustLookAgain
    }

    private nonisolated static func decodeIndex(_ data: Data) async throws -> R2Index? {
        struct Version: Decodable { let version: Int }
        if let version = try? JSONDecoder().decode(Version.self, from: data).version, version != R2Index.currentVersion {
            throw MeetingSyncError.newerVersion
        }
        return try? R2JSON.makeDecoder().decode(R2Index.self, from: data)
    }

    private nonisolated static func encode(_ index: R2Index) async throws -> Data { try R2JSON.makeEncoder(pretty: false).encode(index) }

    private func tellPublished(_ index: R2Index) {
        published(state.unindexed ?? R2Publication(), BucketContents(meetings: index.meetings, hasAllMoves: !state.foldersDirty && state.shared.foldersToWrite == nil))
        // After the listener has saved it.
        if state.unindexed != nil { update { $0.unindexed = nil } }
    }

    /// Meeting → folder, as this Mac last knew the bucket.
    public var knownPlaces: [String: MeetingFolders.Folder.ID] { state.shared.folders?.meetings ?? [:] }

    // MARK: - Deletions

    /// What version 0.10 deleted and did not send. It said nothing of other Macs, so they keep theirs.
    private var unmarkedDeletions: [String] { state.pendingDeletes.filter { !deletedMeetings.contains($0) } }

    /// The mark first, so that nobody brings the meeting back while its files go. Also marks here what
    /// was deleted with another bucket.
    private func sendDeletions(_ bucket: Bucket, index: R2Index) async throws {
        for id in unmarkedDeletions { try await bucket.deleteFiles(of: id) }
        for id in deletedMeetings.subtracting(state.shared.marked).union(state.pendingDeletes).subtracting(unmarkedDeletions).sorted() {
            if state.pendingDeletes.contains(id), files.hasFolder(id), !state.deleting.contains(id) {
                // The user put it back, as from a backup.
                keeps(id)
                continue
            }
            let mark = files.mark(of: id) ?? R2DeletionMark(id: id, deletedAt: wholeSeconds, endedAt: nil)
            let line = index.meetings.first { $0.id == id }
            let wasSent = state.shared.meetings[id] != nil || state.shared.sending[id] != nil
            if !wasSent, let line, Self.areDifferent(id, line.endedAt, mark.endedAt) {
                // Another Mac's recording, with the ID that an old version gave both.
                forgetDeletion(id)
                save()
                continue
            }
            var isFirst = if wasSent || line != nil { true } else { try await !bucket.files(of: id).isEmpty }
            let key = R2Layout.markKey(id: id)
            let data = try R2JSON.makeEncoder().encode(mark)
            do {
                _ = try await bucket.put(data, at: key, over: nil)
            } catch R2Error.changedMeanwhile {
                // Another Mac's, or this one's before a quit.
                if case .found(let object) = try await bucket.get(key), object.data != data {
                    isFirst = false
                    // A broken one would leave the meeting on the other Macs.
                    if JSONValue.parse(object.data) == nil { _ = try await bucket.put(data, at: key, over: object.etag) }
                }
            }
            try await bucket.deleteFiles(of: id)
            state.shared.marked.insert(id)
            forget(id)
            update { if $0.pendingDeletes.contains(id) { $0.completeDelete(id, isFirst: isFirst) } }
        }
    }

    /// Deletes here what is marked in the bucket, except what is being recorded, transcribed, or
    /// exported: that goes when it is over.
    private func removeMarkedMeetings(_ bucket: Bucket) async throws {
        var gone: Set<String> = []
        for id in files.ids.intersection(state.shared.marked).subtracting(state.pendingDeletes).sorted() where !isBusy(id) {
            guard let mark = try await bucket.mark(of: id), !isBusy(id) else { continue }
            if let record = files.record(of: id), Self.areDifferent(id, record.endedAt, mark.endedAt) {
                try giveOwnID(id)
                continue
            }
            do {
                try MeetingStore.delete(files.folder(of: id))
            } catch {
                log.error("a meeting deleted on another Mac is still here: \(String(describing: error), privacy: .public)")
                isSettled = false
                continue
            }
            forget(id)
            gone.insert(id)
        }
        guard !gone.isEmpty else { return }
        save()
        forgotten(gone.sorted())
        target?.meetingsChanged(gone)
    }

    private func forget(_ id: String) {
        files.forgetCopies(of: id)
        unkeptBases[id] = nil
        state.pendingUpserts.removeAll { $0 == id }
        state.unindexed?.uploaded.removeAll { $0.id == id }
        state.shared.meetings[id] = nil
        state.shared.copies.remove(id)
        state.shared.sending[id] = nil
        state.shared.unsettled[id] = nil
        state.shared.refused[id] = nil
    }

    /// Whether two recordings only share their ID, which was possible up to version 0.10.
    private static func areDifferent(_ id: String, _ one: Date?, _ other: Date?) -> Bool {
        guard isOldID(id) else { return false }
        // One that a crash cut off has no end, and never gets one.
        guard let one, let other else { return one != other }
        return abs(one.timeIntervalSince(other)) >= 1
    }

    private static func isOldID(_ id: String) -> Bool { id.wholeMatch(of: #/\d{8}-\d{6}(-\d{1,3})?/#) != nil }

    /// Gives this Mac's recording an ID of its own, and leaves the old one to the other Mac's.
    private func giveOwnID(_ id: String) throws {
        let new = ["", "-2", "-3", "-4"].map { "\(id)-\(mac.code)\($0)" }.first { !files.hasFolder($0) && !deletedMeetings.contains($0) } ?? "\(id)-\(mac.code)-5"
        let folders = folderStore.load()
        try files.move(id, to: new)
        forget(id)
        if let folder = folders.meetings[id] {
            var moved = folders.without([id])
            moved.move(new, to: folder)
            try folderStore.save(moved)
            state.shared.folders = state.shared.folders ?? MeetingFolders()
            state.shared.folders?.adoptPlace(of: id, from: folders)
            state.foldersDirty = true
            target?.foldersChanged(moved)
        }
        update { $0.enqueueUpsert(new) }
        mustLookAgain = true
        target?.meetingsChanged([id, new])
    }

    // MARK: - Meetings

    private func isBusy(_ id: String) -> Bool {
        let state = files.record(of: id)?.state
        return state == .recording || state == .transcribing || target?.isBusy(id) == true
    }

    private func hasNews(_ id: String) -> Bool { state.pendingUpserts.contains(id) || state.shared.sending[id] != nil }

    private func syncMeetings(_ bucket: Bucket, index: R2Index, listed: [String: [String: String]]?, isFull: Bool) async throws {
        var lines: [String: R2MeetingSummary] = [:]
        for var line in index.meetings where R2Layout.isMeetingID(line.id) {
            line.etags = line.etags?.filter { R2Layout.isSyncedFileName($0.key) }
            lines[line.id] = line
        }
        updates = updates.filter { id, update in update.old?.etags == lines[id]?.etags && update.new.etags == state.shared.meetings[id]?.etags }
        let here = files.ids
        for id in state.pendingUpserts where !here.contains(id) { state.pendingUpserts.removeAll { $0 == id } }
        let all = here.union(lines.keys).union(isFull ? listed.map { Set($0.keys) } ?? [] : [])
            .subtracting(deletedMeetings).subtracting(state.shared.marked).subtracting(state.pendingDeletes)
        // The newest first.
        var due: [String] = []
        for id in all.sorted(by: >) {
            let isDue = here.contains(id) ? try await isDue(id, line: lines[id], listed: listed.map { $0[id] ?? [:] }, isFull: isFull)
                : state.shared.refused[id].map { $0 != (lines[id]?.etags ?? listed?[id]) } ?? true
            if isDue { due.append(id) }
        }
        var listed = listed
        if listed == nil, due.filter({ hasNews($0) || lines[$0]?.etags == nil }).count > 3 { listed = try await bucket.meetings() }

        // What comes first, so that a key that may only read still brings all of it.
        due = due.filter { !hasNews($0) } + due.filter(hasNews)
        for start in stride(from: 0, to: due.count, by: downloadsAtOnce) {
            changedHere = []
            defer { if !changedHere.isEmpty { target?.meetingsChanged(changedHere) } }
            try await withThrowingTaskGroup(of: Void.self) { [listed] group in
                for id in due[start..<min(start + downloadsAtOnce, due.count)] {
                    group.addTask {
                        do {
                            try await self.sync(id, bucket, line: lines[id], listed: listed.map { $0[id] ?? [:] })
                        } catch let error as MeetingSyncError {
                            await self.skip(id, error)
                        }
                    }
                }
                try await group.waitForAll()
            }
            save()
        }
    }

    /// One meeting that cannot be read must not keep the others from coming.
    private func skip(_ id: String, _ error: MeetingSyncError) {
        log.error("a meeting is left out of the sync: \(String(describing: error), privacy: .public)")
        (problem, isSettled) = (error, false)
    }

    /// Whether a meeting that is on this Mac needs a closer look.
    private func isDue(_ id: String, line: R2MeetingSummary?, listed: [String: String]?, isFull: Bool) async throws -> Bool {
        let (known, hasNews) = (state.shared.meetings[id], hasNews(id))
        // This Mac has just brought it in step, and only index.json was written again since.
        if updates[id] != nil, !hasNews { return false }
        guard let record = files.record(of: id) else {
            // A broken meeting.json comes back from the bucket.
            return known != nil && line != nil && target?.isBusy(id) != true && state.shared.refused[id] == nil
        }
        guard record.id == id else { return false }
        let isInStep = known != nil && line?.etags == known?.etags
        if isBusy(id) {
            if !isInStep { isSettled = false }
            return false
        }
        if hasNews { return true }
        guard let line else { return !isCopy(id) || known != nil }
        if !isInStep { return state.shared.refused[id].map { $0 != line.etags } ?? true }
        if line.recordedBy == nil, recordedBy(record, line) != nil { return true }
        guard isFull, let known else { return false }
        if let listed, listed != known.etags { return true }
        let files = files
        do {
            let (isChanged, isWhole) = try await Task.detached(priority: .utility) {
                let here = try files.read(id)
                return (Self.differ(here, from: known), here.map { Set($0.keys).isSuperset(of: known.etags.keys) } ?? true)
            }.value
            if isChanged { state.enqueueUpsert(id) }
            return isChanged || !isWhole
        } catch let error as MeetingSyncError {
            skip(id, error)
            return false
        }
    }

    /// nil when nobody says.
    private func recordedBy(_ record: MeetingRecord, _ line: R2MeetingSummary?) -> String? {
        record.recordedBy ?? line?.recordedBy ?? (files.record(of: record.id) == nil || isCopy(record.id) ? nil : mac.id)
    }

    /// Brings one meeting in step, both ways.
    private func sync(_ id: String, _ bucket: Bucket, line: R2MeetingSummary?, listed: [String: String]?) async throws {
        let known = state.shared.meetings[id]
        let isNewHere = !files.hasFolder(id)
        /// The ETags of the files in the bucket. index.json saves asking for them, and a file that
        /// turns out to be another one shows that it was wrong.
        var (there, isListed) = (listed ?? [:], listed != nil)
        if !hasNews(id), let etags = line?.etags, listed == nil {
            there = etags
        } else if listed == nil {
            (there, isListed) = (try await bucket.files(of: id), true)
        }
        // Only a version up to 0.10 leaves out the ETags. It knows nothing of what a later one did, so the
        // Mac that counts as the one that recorded the meeting decides, and the others wait for it.
        let isByOldVersion = line != nil && line?.etags == nil && known?.recordedBy != nil && !there.isEmpty && known?.etags != there && state.shared.sending[id] == nil
        if isByOldVersion, known?.recordedBy != mac.id { return isSettled = false }

        for attempt in 0..<Self.attempts {
            if attempt > 0 {
                await pause(Double(attempt) * 0.2)
                (there, isListed) = (try await bucket.files(of: id), true)
            }
            if there.isEmpty {
                guard line != nil || known != nil || !isNewHere else { return }
                if try await bucket.mark(of: id) != nil {
                    // Another Mac is deleting it right now.
                    (isSettled, mustLookAgain) = (false, true)
                    return
                }
                if isNewHere || isCopy(id) {
                    // The bucket lost it. What is here stays here.
                    state.shared.meetings[id] = nil
                    state.pendingUpserts.removeAll { $0 == id }
                    return
                }
            } else if isListed, !mayTake(id, there, line: line, known: known, isNewHere: isNewHere) {
                isSettled = false
                return
            }

            let isPending = state.pendingUpserts.contains(id)
            let raw = try files.read(id)
            guard isNewHere == (raw == nil) else { return isSettled = false }
            // A damaged file counts as missing, so that no other Mac gets it.
            let local = await Self.undamaged(raw)
            // A change can be here without a note of it, as when only that did not fit on the disk.
            let hasNews = self.hasNews(id) || Self.differ(local, from: known)
            var base = isPending ? try unkeptBases[id] ?? files.base(of: id) ?? known.flatMap { files.aside(of: id, as: $0.etags) } : nil
            // What was sent without hearing that it arrived, but did, is in common too.
            let arrived = try files.sent(of: id, as: there)
            if !arrived.isEmpty { base = (base ?? [:]).merging(arrived) { $1 } }
            var remote: SyncedFiles
            do {
                guard let found = try await fetch(id, there, from: [local, base], bucket) else { continue }
                remote = found
            } catch R2Error.tooLarge {
                return refuse(id, line?.etags ?? there, "too large")
            }
            if !there.isEmpty {
                switch await Self.check(remote, id: id) {
                case .good: break
                // The rest of an upload that was cut off, or that went bad there.
                case .broken where !isNewHere && !isCopy(id): remote = [:]
                case .broken: return refuse(id, line?.etags ?? there, "unreadable")
                case .newer: return refuse(id, line?.etags ?? there, "of a newer version")
                }
            }
            // What one side has not changed since this Mac was in step is what both had then.
            if hasNews, let known {
                let same = remote.filter { known.etags[$0.key] == there[$0.key] }
                    .merging((local ?? [:]).filter { arrived[$0.key] == nil && known.etags[$0.key] == $0.value.md5 }) { $1 }
                if !same.isEmpty { base = (base ?? [:]).merging(same) { $1 } }
            }
            if isByOldVersion, let past = known?.past {
                // What this meeting was before is an old copy, and no change.
                let old = remote.filter { past.contains(there[$0.key] ?? "") }
                if !old.isEmpty { base = (base ?? (hasNews ? [:] : local ?? [:])).merging(old) { $1 } }
            }
            if known == nil, let mine = local.flatMap(Self.record), let theirs = Self.record(remote), Self.areDifferent(id, mine.endedAt, theirs.endedAt) {
                if isBusy(id) { return isSettled = false }
                return try giveOwnID(id)
            }
            // Without news, what is here is what both had in common.
            let common = base ?? (hasNews || known == nil ? nil : local)
            // Only the Mac that recorded a meeting makes new text for it.
            let isMine = Self.record(remote).flatMap { recordedBy($0, line) } == mac.id
            let withoutBase: MeetingMerge.WithoutBase = known == nil && line?.etags == nil ? .takeLocal
                : .prefer(names: hasNews ? .local : .remote, text: hasNews || isMine ? .local : .remote)
            let merged = await Self.merge(base: common, local: local, remote: remote, withoutBase: withoutBase)
            let replaced = Set(there.values)
            let news = R2Layout.syncedMeetingFiles.filter { merged[$0] != nil && merged[$0] != remote[$0] }
            if !news.isEmpty {
                guard isListed else { continue }
                let sending = news.reduce(into: [:]) { $0[$1] = merged[$1]!.md5 }
                if let local { try files.willSend(local, as: sending, of: id) }
                update {
                    $0.shared.sending[id] = sending
                    $0.indexDirty = true
                }
                do {
                    for name in news {
                        there[name] = try await bucket.put(merged[name]!, at: R2Layout.objectKey(meetingId: id, fileName: name), over: there[name])
                    }
                } catch R2Error.changedMeanwhile {
                    continue
                }
            }
            // Without any news, whoever wrote the line has told of it.
            let isSent = !news.isEmpty || state.shared.sending[id] != nil || (isPending && line?.etags != there)
            return try await finish(id, line: line, local: raw, merged: merged, etags: there, over: replaced, isSent: isSent)
        }
        isSettled = false
    }

    /// Whether these files belong together. Files that index.json does not name may be half of what
    /// another Mac is writing. It has some time to finish.
    private func mayTake(_ id: String, _ there: [String: String], line: R2MeetingSummary?, known: R2SharedState.Meeting?, isNewHere: Bool) -> Bool {
        // A line without ETags comes from an old version, which writes it after the files.
        let isExpected = there == known?.etags || (line.map { $0.etags == nil || $0.etags == there } ?? (known == nil && !isNewHere))
        if isExpected || state.shared.sending[id] != nil {
            state.shared.unsettled[id] = nil
            return true
        }
        if let seen = state.shared.unsettled[id], seen.etags == there { return isOver(Self.patience, since: seen.since) }
        state.shared.unsettled[id] = .init(etags: there, since: now())
        return false
    }

    /// Reads the files that this Mac does not have, and all or nothing: nil when one is not the one
    /// that `etags` names.
    private func fetch(_ id: String, _ etags: [String: String], from here: [SyncedFiles?], _ bucket: Bucket) async throws -> SyncedFiles? {
        let own = await Task.detached(priority: .utility) {
            here.compactMap { $0 }.flatMap(\.values).reduce(into: [:]) { $0[$1.md5] = $1 }
        }.value
        var found: SyncedFiles = [:]
        for (name, etag) in etags.sorted(by: { $0.key < $1.key }) {
            if let data = own[etag] {
                found[name] = data
            } else {
                guard case .found(let object) = try await bucket.get(R2Layout.objectKey(meetingId: id, fileName: name)), object.etag == etag else { return nil }
                found[name] = object.data
            }
        }
        return found
    }

    private func refuse(_ id: String, _ etags: [String: String], _ why: String) {
        log.error("the files of a meeting in the bucket are \(why, privacy: .public)")
        state.shared.refused[id] = etags
        state.shared.unsettled[id] = nil
    }

    /// The bucket has `merged` now. Puts it here too, on top of what `local` was when it was read.
    private func finish(_ id: String, line: R2MeetingSummary?, local: SyncedFiles?, merged: SyncedFiles, etags: [String: String], over replaced: Set<String>, isSent: Bool) async throws {
        guard let record = Self.record(merged) else { return }
        let recordedBy = recordedBy(record, line)
        let (summary, news) = await Self.describe(merged, record: record, line: line, etags: etags, recordedBy: recordedBy, isMine: recordedBy == mac.id)
        let current = try files.read(id)
        if goneHere.contains(id) {
            // The others may have it by now.
            try willDelete(id, isOn: true)
            didDelete(id)
            mustLookAgain = true
        }
        // The user may have deleted it while it was sent or read.
        guard !state.pendingDeletes.contains(id), (local == nil) == (current == nil) else { return isSettled = false }

        let isBusy = local != nil && isBusy(id)
        // While it is being transcribed again its files stay as they are. What this Mac had changed
        // until now is in the bucket, so from now on `local` is what both have in common.
        let isPending = isBusy || current != local
        let new = isBusy ? current! : isPending ? MeetingMerge.merge(base: local, local: current!, remote: merged) : merged
        let known = state.shared.meetings[id]
        let past = replaced.union(known?.past ?? []).union(known?.etags.values.map { $0 } ?? []).subtracting(etags.values)
        let change = SyncedMeetingFiles.Change(
            id: id, meeting: .init(etags: etags, recordedBy: recordedBy, past: Self.isOldID(id) && !past.isEmpty ? past : nil), isCopy: local == nil ? recordedBy != mac.id : isCopy(id), isPending: isPending)
        if isPending || new != current {
            try setAside(current, of: id)
            try files.plan(change, files: new.filter { current?[$0.key] != $0.value }, over: current, base: isPending ? isBusy ? local : merged : nil)
            _ = try files.apply(id)
        }
        note(change)
        if new != current { changedHere.insert(id) }
        if isPending { isSettled = false }
        // What this Mac sent just before is not told yet, and is so with the latest.
        let isUntold = state.unindexed?.uploaded.contains { $0.id == id } == true
        if isSent || isUntold { state.sent(news) } else { learned([news]) }
        updates[id] = (line, summary)
        if isSent { save() }
    }

    private func note(_ change: SyncedMeetingFiles.Change) {
        let id = change.id
        state.shared.meetings[id] = change.meeting
        if change.isCopy { state.shared.copies.insert(id) }
        state.shared.sending[id] = nil
        state.shared.unsettled[id] = nil
        state.shared.refused[id] = nil
        state.pendingUpserts.removeAll { $0 == id }
        unkeptBases[id] = nil
        if change.isPending { state.enqueueUpsert(id) }
        plans.append(id)
    }

    // MARK: - Reading the files

    private enum Check { case good, broken, newer }

    private nonisolated static func record(_ files: SyncedFiles) -> MeetingRecord? {
        files[MeetingStore.recordFileName].flatMap { try? MeetingStore.decoder.decode(MeetingRecord.self, from: $0) }
    }

    /// Without the files that a full disk or a crash left empty or broken.
    private nonisolated static func undamaged(_ files: SyncedFiles?) async -> SyncedFiles? {
        files?.filter { name, data in
            if name.hasSuffix(".json") { return JSONValue.parse(data) != nil }
            return !data.isEmpty && (name != MeetingStore.speakersFileName || data.split(separator: 0x0A).contains { JSONValue.parse(Data($0)) != nil })
        }
    }

    private nonisolated static func check(_ files: SyncedFiles, id: String) async -> Check {
        struct Version: Decodable { let version: Int }
        for name in [MeetingStore.recordFileName, MeetingStore.transcriptFileName, MeetingStore.participantsFileName] {
            guard let data = files[name] else { continue }
            guard let version = try? JSONDecoder().decode(Version.self, from: data).version else { return .broken }
            if version != 1 { return .newer }
        }
        guard let record = record(files), record.id == id, record.state == .done || record.state == .interrupted else { return .broken }
        if let data = files[MeetingStore.transcriptFileName] {
            guard let transcript = try? MeetingStore.decoder.decode(Transcript.self, from: data), transcript.meetingId == id else { return .broken }
        }
        if let data = files[MeetingStore.participantsFileName], (try? JSONDecoder().decode(CallParticipants.self, from: data)) == nil { return .broken }
        return .good
    }

    private nonisolated static func merge(base: SyncedFiles?, local: SyncedFiles?, remote: SyncedFiles, withoutBase: MeetingMerge.WithoutBase) async -> SyncedFiles {
        local.map { MeetingMerge.merge(base: base, local: $0, remote: remote, withoutBase: withoutBase) } ?? remote
    }

    /// The line for index.json, and what the webhooks want to know.
    private nonisolated static func describe(_ files: SyncedFiles, record: MeetingRecord, line: R2MeetingSummary?, etags: [String: String],
                                             recordedBy: String?, isMine: Bool) async -> (R2MeetingSummary, PublishedMeeting) {
        let transcript = files[MeetingStore.transcriptFileName].flatMap { try? MeetingStore.decoder.decode(Transcript.self, from: $0) }
        let inCall = files[MeetingStore.participantsFileName].flatMap { try? JSONDecoder().decode(CallParticipants.self, from: $0) }?.names ?? []
        var summary = R2MeetingSummary(
            id: record.id, state: record.state.rawValue, startedAt: record.startedAt, endedAt: record.endedAt, title: record.title,
            participants: Transcript.names(of: transcript, inCall: inCall), hasTranscript: transcript != nil, pass: transcript?.pass.rawValue,
            segmentCount: transcript?.visibleSegments.count ?? 0, files: R2Layout.syncedMeetingFiles.filter { files[$0] != nil },
            recordedBy: recordedBy, etags: etags)
        summary.unknown = line?.unknown ?? [:]
        return (summary, PublishedMeeting(record: record, files: files, isFinal: transcript?.pass == .final, isMine: isMine))
    }

    // MARK: - index.json

    /// Puts into `index` what this Mac knows better.
    private func bring(_ index: inout R2Index, without unmarked: Set<String>) {
        let gone = deletedMeetings.union(state.shared.marked).union(unmarked)
        for (id, update) in updates where !gone.contains(id) {
            if let place = index.meetings.firstIndex(where: { $0.id == id }) { index.meetings[place] = update.new } else { index.meetings.append(update.new) }
        }
        index.meetings.removeAll { gone.contains($0.id) }
        index.meetings.sort { ($0.startedAt, $0.id) > ($1.startedAt, $1.id) }

        let others = index.macs ?? [:]
        state.shared.macs.merge(others) { $1 }
        state.shared.macs[mac.id] = macName()
        index.macs = state.shared.macs

        let folders = state.shared.folders ?? MeetingFolders()
        index.folders = folders.folders.map { R2Folder(id: $0.id, name: $0.name) }
        index.foldersEtag = state.shared.foldersEtag
        for place in index.meetings.indices {
            let folder = folders.folder(of: index.meetings[place].id)
            index.meetings[place].folderId = folder?.id
            index.meetings[place].folderName = folder?.name
        }
    }

    // MARK: - Folders

    private func syncFolders(_ bucket: Bucket) async throws {
        for attempt in 0..<Self.attempts {
            if attempt > 0 { await pause(Double(attempt) * 0.2) }
            if let folders = try writeFolders() { target?.foldersChanged(folders) }
            let isKnown = !state.foldersDirty && state.shared.folders.map { deletedMeetings.isDisjoint(with: $0.meetings.keys) } ?? false
            let reading = try await bucket.get(R2Layout.foldersKey, unless: isKnown ? state.shared.foldersEtag : nil)
            var (json, etag): (JSONValue?, String?)
            switch reading {
            case .unchanged: return
            case .missing: break
            case .found(let object): (json, etag) = (JSONValue.parse(object.data), object.etag)
            }
            if let version = json?["version"], version != .integer(Int64(MeetingFolders.currentVersion)) { throw MeetingSyncError.newerVersion }
            // One that cannot be read is written again, and nothing missing in it was deleted.
            let remote = json.flatMap { try? JSONDecoder().decode(MeetingFolders.self, from: (try? MeetingStore.encoded($0)) ?? Data()) }
            let isWhole = remote != nil && json?["shared"] == .bool(true)
            var base = state.shared.folders ?? MeetingFolders()
            // A file that is gone or broken does not mean that the user deleted the folders.
            let local = folderStore.read() ?? base
            if let sent = state.shared.foldersSent, let remote { base.adopt(sent, whereAlsoIn: remote) }
            let merged = MeetingFolders.merged(base: base, local: local, remote: remote ?? MeetingFolders(), remoteIsWhole: isWhole)
                .without(deletedMeetings)
            if merged != remote || !isWhole, merged != MeetingFolders() || etag != nil {
                update { ($0.shared.folders, $0.shared.foldersSent) = (base, local) }
                do {
                    etag = try await bucket.put(try Self.encode(merged, over: remote == nil ? nil : json), at: R2Layout.foldersKey, over: etag)
                    state.indexDirty = true
                } catch R2Error.changedMeanwhile {
                    continue
                }
            }
            // What the user changed while it was sent goes on top.
            let current = folderStore.read() ?? local
            let new = current == local ? merged : MeetingFolders.merged(base: local, local: current, remote: merged, remoteIsWhole: true)
            update {
                $0.shared.folders = merged
                $0.shared.foldersSent = nil
                $0.shared.foldersEtag = etag
                $0.foldersDirty = new != merged
                $0.shared.foldersToWrite = new == current ? nil : .init(old: current, new: new)
            }
            if new != merged { isSettled = false }
            if let written = try writeFolders() { target?.foldersChanged(written) }
            return
        }
        isSettled = false
    }

    /// `shared` says that whoever wrote it knew the folders of all Macs.
    private static func encode(_ folders: MeetingFolders, over old: JSONValue?) throws -> Data {
        var json = old ?? .object([:])
        let known = Dictionary((json["folders"]?.array ?? []).compactMap { folder in folder["id"]?.string.map { ($0, folder) } }) { first, _ in first }
        json["version"] = .integer(Int64(MeetingFolders.currentVersion))
        json["shared"] = .bool(true)
        json["folders"] = .array(folders.folders.map { folder in
            var value = known[folder.id] ?? .object(["id": .string(folder.id)])
            value["name"] = .string(folder.name)
            return value
        })
        json["meetings"] = .object(folders.meetings.mapValues(JSONValue.string))
        return try MeetingStore.encoded(json)
    }
}

enum MeetingSyncError: Error, CustomStringConvertible {
    case newerVersion
    /// The files of this meeting are here, but cannot be read.
    case unreadable(String)

    var description: String {
        switch self {
        case .newerVersion: "新しい版の kikitori が使っているバケットです。この Mac の kikitori も更新してください。"
        case .unreadable(let id): "この Mac にある会議のファイルを読めません: \(id)"
        }
    }
}
