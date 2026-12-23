import Foundation
import KikitoriR2

/// What the sync needs of the library.
@MainActor
protocol MeetingSyncTarget: AnyObject {
    /// Whether the meeting is being recorded, transcribed, or exported, so that its files must stay.
    func isBusy(_ id: String) -> Bool
    /// These meetings came, changed, or went because of another Mac.
    func meetingsChanged(_ ids: Set<String>)
    func foldersChanged(_ folders: MeetingFolders)
}

/// Brings this Mac and the bucket in step (docs/r2-sync.md). The files of the meetings are what counts;
/// index.json only lists them. Every write names the version it replaces, so that no Mac undoes what it
/// has not seen, and every step can be done again after a quit.
@MainActor
final class MeetingSync {
    /// How long files may differ from index.json before another Mac than their writer sets it right.
    static let patience: TimeInterval = 600
    static let fullCheckInterval: TimeInterval = 86_400
    private static let attempts = 8

    private(set) var state: R2SyncQueueState { didSet { stateChanged(state) } }
    var stateChanged: (R2SyncQueueState) -> Void = { _ in }
    weak var target: MeetingSyncTarget?
    /// index.json is in the bucket now, and says what this Mac changed.
    var published: (R2Publication) -> Void = { _ in }
    /// These are in the bucket as another Mac left them, or as they have long been.
    var learned: ([PublishedMeeting]) -> Void = { _ in }
    /// Another Mac deleted these.
    var forgotten: ([String]) -> Void = { _ in }

    private let remote: R2RemoteStorage
    private let store: R2SyncQueueStore
    private let files: SyncedMeetingFiles
    private let folderStore: MeetingFolderStore
    private let mac: MacIdentity
    private let macName: () -> String
    private let now: () -> Date
    private let pause: (TimeInterval) async -> Void
    private let downloadsAtOnce: Int

    /// The changes on disk that r2-sync.json does not have yet.
    private var plans: [String] = []
    /// The new lines for index.json, and the ones that they were made from.
    private var updates: [String: (old: R2MeetingSummary?, new: R2MeetingSummary)] = [:]
    /// Whether everything that index.json lists is here.
    private var isSettled = true
    /// Whether something came up that only another look at everything can handle.
    private var mustLookAgain = false
    private var changedHere: Set<String> = []

    init(remote: R2RemoteStorage, store: R2SyncQueueStore, meetingsRoot: URL, folderStore: MeetingFolderStore,
         mac: MacIdentity, macName: @escaping () -> String, now: @escaping () -> Date,
         downloadsAtOnce: Int = 6, pause: @escaping (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }) {
        (self.remote, self.store, self.folderStore, self.mac, self.macName) = (remote, store, folderStore, mac, macName)
        (self.now, self.downloadsAtOnce, self.pause) = (now, downloadsAtOnce, pause)
        files = SyncedMeetingFiles(root: meetingsRoot, directory: store.directory)
        state = store.load()
        finishCutOffChanges()
    }

    // MARK: - What happens on this Mac

    /// Call it before a change to the files of a meeting.
    func willChange(_ id: String) {
        // Without an earlier version in the bucket there is nothing to compare with.
        if state.shared.meetings[id] != nil, !state.pendingUpserts.contains(id) {
            do {
                try files.setBase(try files.read(id), of: id)
            } catch {
                log.error("the state before a change was not kept: \(String(describing: error), privacy: .public)")
            }
        }
        changed(id)
    }

    func changed(_ id: String) { update { $0.enqueueUpsert(id) } }

    /// Call it before the folder of the meeting goes.
    func willDelete(_ id: String) {
        // Whole seconds, as they are in the file.
        let time = Date(timeIntervalSince1970: now().timeIntervalSince1970.rounded(.down))
        update { $0.enqueueDelete(id, mark: R2DeletionMark(id: id, deletedAt: time, endedAt: files.record(of: id)?.endedAt)) }
    }

    /// The folder could not be deleted after all.
    func keeps(_ id: String) { update { $0.enqueueUpsert(id) } }

    func foldersChanged() { update { $0.enqueueFoldersChanged() } }

    var deletedMeetings: Set<String> { state.shared.deleted }

    func recorder(of record: MeetingRecord) -> MeetingRecorder {
        let (id, isCopy) = (record.recordedBy ?? state.shared.meetings[record.id]?.recordedBy, isCopy(record.id))
        if id == mac.id || (id == nil && !isCopy) { return .thisMac }
        return .other(name: id.flatMap { state.shared.macs[$0] }, isCopy: isCopy)
    }

    /// The other Macs read the name in index.json.
    func macRenamed() { update { $0.indexDirty = true } }

    private func isCopy(_ id: String) -> Bool { state.shared.copies.contains(id) }

    func failed(_ error: Error) { update { $0.lastError = "\(error)" } }

    private func update(_ change: (inout R2SyncQueueState) -> Void) {
        change(&state)
        save()
    }

    private func save() {
        guard store.save(state) else { return }
        for id in plans {
            files.forgetPlan(id)
            if state.shared.sending[id] == nil { try? files.forgetSent(id) }
            if !state.pendingUpserts.contains(id) { try? files.setBase(nil, of: id) }
        }
        plans = []
    }

    private func finishCutOffChanges() {
        files.cleanUp()
        for id in files.plannedChanges {
            if state.pendingDeletes.contains(id) { files.forgetPlan(id) } else if let change = try? files.apply(id) { note(change) }
        }
        // The user has confirmed these already.
        for id in state.pendingDeletes where files.record(of: id) != nil { try? MeetingStore.delete(files.folder(of: id)) }
        if let folders = state.shared.foldersToWrite {
            try? folderStore.save(folders)
            state.shared.foldersToWrite = nil
        }
        if !plans.isEmpty { save() }
        files.keepOnly(bases: Set(state.pendingUpserts), sent: Set(state.shared.sending.keys))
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
    func run(_ config: R2ConnectionConfig, isFull: Bool) async throws {
        useBucket("\(config.endpointURL?.absoluteString ?? "")/\(config.bucket)")
        let bucket = Bucket(remote: remote, config: config)
        var isFull = isFull || state.shared.lastFullCheck.map { now().timeIntervalSince($0) >= Self.fullCheckInterval } ?? true
            || state.shared.unsettled.values.contains { now().timeIntervalSince($0.since) >= Self.patience }
        updates = [:]
        defer { save() }
        for attempt in 0..<Self.attempts {
            if attempt > 0 { await pause(Double(attempt) * 0.5) }
            if try await pass(bucket, isFull: &isFull) {
                state.lastSyncedAt = now()
                state.lastError = nil
                return
            }
        }
        throw R2Error.changedMeanwhile
    }

    /// Nothing known about one bucket holds for another. The meetings here stay, and those that this
    /// Mac did not get from the old one go to the new one.
    private func useBucket(_ name: String) {
        guard state.shared.bucket != name else { return }
        let isFirst = state.shared.bucket == nil
        var shared = R2SharedState()
        shared.bucket = name
        shared.marks = state.shared.marks
        shared.copies = state.shared.copies
        shared.macs = state.shared.macs
        state.shared = shared
        guard !isFirst else { return }
        try? files.forgetAll()
        state.unindexed = nil
        for id in files.ids where !shared.copies.contains(id) { state.enqueueUpsert(id) }
        save()
    }

    /// Goes once through everything. False when another Mac wrote index.json in the meantime.
    private func pass(_ bucket: Bucket, isFull: inout Bool) async throws -> Bool {
        (isSettled, mustLookAgain) = (true, false)
        let mustRead = isFull || state.hasPendingWork || state.unindexed != nil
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
        if isFull || etag != state.shared.indexEtag || state.hasPendingWork {
            let marked = Set(try await bucket.list(R2Layout.deletedPrefix).compactMap { R2Layout.markedMeeting(key: $0.key) })
            let new = marked.subtracting(state.shared.deleted)
            if new.count > 3, listed == nil { listed = try await bucket.meetings() }
            for id in new.union(marked.intersection(index.meetings.map(\.id))).sorted() where listed.map({ $0[id] != nil }) ?? true {
                try await bucket.deleteFiles(of: id)
            }
            // Whatever is left of them in the bucket is gone.
            if !new.isEmpty { update { $0.shared.deleted.formUnion(new) } }
        }
        try await sendDeletions(bucket, index: index)
        try await removeMarkedMeetings(bucket)

        try await syncMeetings(bucket, index: index, listed: listed, isFull: isFull)
        try await syncFolders(bucket)

        bring(&index)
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
        tellPublished()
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

    private func tellPublished() {
        guard let news = state.unindexed else { return }
        published(news)
        // After the listener has saved it.
        update { $0.unindexed = nil }
    }

    // MARK: - Deletions

    /// The mark first, so that nobody brings the meeting back while its files go.
    private func sendDeletions(_ bucket: Bucket, index: R2Index) async throws {
        for id in state.pendingDeletes {
            let mark = state.shared.marks[id] ?? R2DeletionMark(id: id, deletedAt: now(), endedAt: nil)
            let line = index.meetings.first { $0.id == id }
            let wasSent = state.shared.meetings[id] != nil || state.shared.sending[id] != nil
            if !wasSent, let line, Self.areDifferent(id, line.endedAt, mark.endedAt) {
                // Another Mac's recording, with the ID that an old version gave both.
                update { $0.completeDelete(id, isFirst: false) }
                continue
            }
            let isThere = if wasSent || line != nil { true } else { try await !bucket.files(of: id).isEmpty }
            guard isThere else {
                update { $0.completeDelete(id, isFirst: false) }
                continue
            }
            let key = R2Layout.markKey(id: id)
            let data = try R2JSON.makeEncoder().encode(mark)
            var isFirst = true
            do {
                _ = try await bucket.put(data, at: key, over: nil)
            } catch R2Error.changedMeanwhile {
                // Another Mac's, or this one's before a quit.
                if case .found(let object) = try await bucket.get(key) { isFirst = object.data == data }
            }
            try await bucket.deleteFiles(of: id)
            state.shared.deleted.insert(id)
            forget(id)
            update { $0.completeDelete(id, isFirst: isFirst) }
        }
    }

    /// Deletes here what is marked in the bucket, except what is being recorded, transcribed, or
    /// exported: that goes when it is over.
    private func removeMarkedMeetings(_ bucket: Bucket) async throws {
        var gone: Set<String> = []
        for id in files.ids.intersection(state.shared.deleted).sorted() where !isBusy(id) {
            guard case .found(let object) = try await bucket.get(R2Layout.markKey(id: id)),
                  let mark = try? R2JSON.makeDecoder().decode(R2DeletionMark.self, from: object.data),
                  mark.version == R2DeletionMark.currentVersion, mark.id == id, !isBusy(id) else { continue }
            if Self.areDifferent(id, files.record(of: id)?.endedAt, mark.endedAt) {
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
        try? files.setBase(nil, of: id)
        try? files.forgetSent(id)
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
        guard id.wholeMatch(of: #/\d{8}-\d{6}(-\d{1,3})?/#) != nil, let one, let other else { return false }
        return abs(one.timeIntervalSince(other)) >= 1
    }

    /// Gives this Mac's recording an ID of its own, and leaves the old one to the other Mac's.
    private func giveOwnID(_ id: String) throws {
        let new = "\(id)-\(mac.code)"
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
            .subtracting(state.shared.deleted).subtracting(state.pendingDeletes)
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
                    group.addTask { try await self.sync(id, bucket, line: lines[id], listed: listed.map { $0[id] ?? [:] }) }
                }
                try await group.waitForAll()
            }
            save()
        }
    }

    /// Whether a meeting that is on this Mac needs a closer look.
    private func isDue(_ id: String, line: R2MeetingSummary?, listed: [String: String]?, isFull: Bool) async throws -> Bool {
        let (known, hasNews) = (state.shared.meetings[id], hasNews(id))
        // This Mac has just brought it in step, and only index.json was written again since.
        if updates[id] != nil, !hasNews { return false }
        guard let record = files.record(of: id), record.id == id else { return false }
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
        let (files, etags) = (files, known.etags)
        let isAsSent = try await Task.detached(priority: .utility) {
            try files.read(id)?.allSatisfy { name, data in etags[name].map { $0.count != 32 || $0 == data.md5 } ?? false } ?? true
        }.value
        if !isAsSent { state.enqueueUpsert(id) }
        return !isAsSent
    }

    /// nil when nobody says.
    private func recordedBy(_ record: MeetingRecord, _ line: R2MeetingSummary?) -> String? {
        record.recordedBy ?? line?.recordedBy ?? (files.record(of: record.id) == nil || isCopy(record.id) ? nil : mac.id)
    }

    /// Brings one meeting in step, both ways.
    private func sync(_ id: String, _ bucket: Bucket, line: R2MeetingSummary?, listed: [String: String]?) async throws {
        let known = state.shared.meetings[id]
        let isNewHere = files.record(of: id) == nil
        /// The ETags of the files in the bucket. index.json saves asking for them, and a file that
        /// turns out to be another one shows that it was wrong.
        var (there, isListed) = (listed ?? [:], listed != nil)
        if !hasNews(id), let etags = line?.etags, listed == nil {
            there = etags
        } else if listed == nil {
            (there, isListed) = (try await bucket.files(of: id), true)
        }

        for attempt in 0..<Self.attempts {
            if attempt > 0 {
                await pause(Double(attempt) * 0.2)
                (there, isListed) = (try await bucket.files(of: id), true)
            }
            if there.isEmpty {
                guard line != nil || known != nil || !isNewHere else { return }
                if case .found = try await bucket.get(R2Layout.markKey(id: id)) {
                    // Another Mac is deleting it right now.
                    state.shared.deleted.insert(id)
                    mustLookAgain = true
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

            let (hasNews, isPending) = (hasNews(id), state.pendingUpserts.contains(id))
            let local = try files.read(id)
            guard isNewHere == (local == nil) else { return isSettled = false }
            var base = isPending ? try files.base(of: id) : nil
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
                // The rest of an upload that was cut off.
                case .broken where hasNews && !isCopy(id): remote = [:]
                case .broken: return refuse(id, line?.etags ?? there, "unreadable")
                case .newer: return refuse(id, line?.etags ?? there, "of a newer version")
                }
            }
            if known == nil, let local, Self.areDifferent(id, Self.record(local)?.endedAt, Self.record(remote)?.endedAt) {
                return try giveOwnID(id)
            }
            // Without news, what is here is what both had in common.
            let common = base ?? (hasNews || known == nil ? nil : local)
            let withoutBase: MeetingMerge.WithoutBase = line?.etags == nil ? .takeLocal : .prefer(hasNews ? .local : .remote)
            let merged = await Self.merge(base: common, local: local, remote: remote, withoutBase: withoutBase)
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
            return try await finish(id, line: line, local: local, merged: merged, etags: there, isSent: hasNews || !news.isEmpty)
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
        if let seen = state.shared.unsettled[id], seen.etags == there { return now().timeIntervalSince(seen.since) >= Self.patience }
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
    private func finish(_ id: String, line: R2MeetingSummary?, local: SyncedFiles?, merged: SyncedFiles, etags: [String: String], isSent: Bool) async throws {
        guard let record = Self.record(merged) else { return }
        let recordedBy = recordedBy(record, line)
        let (summary, news) = await Self.describe(merged, record: record, line: line, etags: etags, recordedBy: recordedBy, isMine: recordedBy == mac.id)
        let current = try files.read(id)
        // The user may have deleted it while it was sent or read.
        guard !state.pendingDeletes.contains(id), (local == nil) == (current == nil) else { return isSettled = false }

        let isBusy = local != nil && isBusy(id)
        // While it is being transcribed again its files stay as they are. What this Mac had changed
        // until now is in the bucket, so from now on `local` is what both have in common.
        let isPending = isBusy || current != local
        let new = isBusy ? current! : isPending ? MeetingMerge.merge(base: local, local: current!, remote: merged) : merged
        let change = SyncedMeetingFiles.Change(
            id: id, meeting: .init(etags: etags, recordedBy: recordedBy), isCopy: local == nil ? recordedBy != mac.id : isCopy(id), isPending: isPending)
        if isPending || new != current {
            try files.plan(change, files: new.filter { current?[$0.key] != $0.value }, base: isPending ? isBusy ? local : merged : nil)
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
        if change.isPending { state.enqueueUpsert(id) }
        plans.append(id)
    }

    // MARK: - Reading the files

    private enum Check { case good, broken, newer }

    private nonisolated static func record(_ files: SyncedFiles) -> MeetingRecord? {
        files[MeetingStore.recordFileName].flatMap { try? MeetingStore.decoder.decode(MeetingRecord.self, from: $0) }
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
    private func bring(_ index: inout R2Index) {
        let gone = state.shared.deleted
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
            let isKnown = !state.foldersDirty && state.shared.folders.map { state.shared.deleted.isDisjoint(with: $0.meetings.keys) } ?? false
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
            let local = folderStore.load()
            var base = state.shared.folders ?? MeetingFolders()
            if let sent = state.shared.foldersSent, let remote { base.adopt(sent, whereAlsoIn: remote) }
            let merged = MeetingFolders.merged(base: base, local: local, remote: remote ?? MeetingFolders(), remoteIsWhole: isWhole)
                .without(state.shared.deleted)
            if merged != remote || !isWhole, merged != MeetingFolders() || etag != nil {
                update { $0.shared.foldersSent = local }
                do {
                    etag = try await bucket.put(try Self.encode(merged, over: remote == nil ? nil : json), at: R2Layout.foldersKey, over: etag)
                    state.indexDirty = true
                } catch R2Error.changedMeanwhile {
                    continue
                }
            }
            // What the user changed while it was sent goes on top.
            let current = folderStore.load()
            let new = current == local ? merged : MeetingFolders.merged(base: local, local: current, remote: merged, remoteIsWhole: true)
            update {
                $0.shared.folders = merged
                $0.shared.foldersSent = nil
                $0.shared.foldersEtag = etag
                $0.foldersDirty = new != merged
                $0.shared.foldersToWrite = new == current ? nil : new
            }
            if new != merged { isSettled = false }
            guard new != current else { return }
            try folderStore.save(new)
            state.shared.foldersToWrite = nil
            target?.foldersChanged(new)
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
    var description: String { "新しい版の kikitori が使っているバケットです。この Mac の kikitori も更新してください。" }
}
