import Foundation
import KikitoriR2
import SpeakerCues
@testable import MeetingCore

/// The same numbers for the same seed, on every machine.
struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// A bucket with the rules of R2: strongly consistent, and with conditional writes that either take
/// place as a whole or fail with 412. Deletions have no condition.
@MainActor
final class FakeBucket {
    private(set) var objects: [String: R2Object] = [:]
    private(set) var writes: [String] = []
    private(set) var calls: [String: Int] = [:]
    /// Every key that was ever written.
    private(set) var everWritten: Set<String> = []

    var keys: [String] { objects.keys.sorted() }
    subscript(key: String) -> Data? { objects[key]?.data }

    func put(_ data: Data, at key: String, condition: R2WriteCondition?) throws -> String {
        calls["PUT", default: 0] += 1
        switch condition {
        case .isAbsent: if objects[key] != nil { throw R2Error.changedMeanwhile }
        case .has(let etag): if objects[key]?.etag != etag { throw R2Error.changedMeanwhile }
        case nil: break
        }
        let object = R2Object(data: data, etag: data.md5)
        objects[key] = object
        writes.append(key)
        everWritten.insert(key)
        return object.etag
    }

    func get(_ key: String, unless etag: String?, largest: Int = .max) throws -> R2Reading {
        calls["GET", default: 0] += 1
        guard let object = objects[key] else { return .missing }
        if object.etag == etag { return .unchanged }
        guard object.data.count <= largest else { throw R2Error.tooLarge }
        return .found(object)
    }

    func delete(_ key: String) {
        calls["DELETE", default: 0] += 1
        objects[key] = nil
        writes.append("-" + key)
    }

    func list(_ prefix: String?) -> [R2ObjectSummary] {
        calls["LIST", default: 0] += 1
        return objects.filter { $0.key.hasPrefix(prefix ?? "") }.map { R2ObjectSummary(key: $0.key, size: $0.value.data.count, etag: $0.value.etag) }.sorted { $0.key < $1.key }
    }

    func forgetCalls() { (calls, writes) = ([:], []) }

    /// Files of `id`, by name.
    func files(of id: String) -> SyncedFiles {
        objects.reduce(into: [:]) { if let file = R2Layout.meetingFile(key: $1.key), file.id == id { $0[file.name] = $1.value.data } }
    }

    var index: R2Index? { self[R2Layout.indexKey].flatMap { try? R2JSON.makeDecoder().decode(R2Index.self, from: $0) } }
    var folders: MeetingFolders? { self[R2Layout.foldersKey].flatMap { try? JSONDecoder().decode(MeetingFolders.self, from: $0) } }
}

/// One Mac's way to the bucket. `pass` is asked before every call, and may wait or fail.
struct FakeRemote: R2RemoteStorage {
    enum Moment { case before(isWrite: Bool, key: String), after(isWrite: Bool, key: String) }
    let bucket: FakeBucket
    var pass: @MainActor @Sendable (Moment) async throws -> Void = { _ in }

    func verifyConnection(config: R2ConnectionConfig) async throws {}

    func putObject(config: R2ConnectionConfig, key: String, data: Data, contentType: String, condition: R2WriteCondition) async throws -> String {
        try await pass(.before(isWrite: true, key: key))
        let etag = try await bucket.put(data, at: key, condition: condition)
        try await pass(.after(isWrite: true, key: key))
        return etag
    }

    func getObject(config: R2ConnectionConfig, key: String, unlessETag: String?, largest: Int) async throws -> R2Reading {
        try await pass(.before(isWrite: false, key: key))
        return try await bucket.get(key, unless: unlessETag, largest: largest)
    }

    func deleteObject(config: R2ConnectionConfig, key: String) async throws {
        try await pass(.before(isWrite: true, key: key))
        await bucket.delete(key)
        try await pass(.after(isWrite: true, key: key))
    }

    func listAllObjects(config: R2ConnectionConfig, prefix: String?) async throws -> [R2ObjectSummary] {
        try await pass(.before(isWrite: false, key: prefix ?? ""))
        return await bucket.list(prefix)
    }
}

/// A Mac with its folder of meetings: what `MeetingLibrary` and `R2SyncService` do, step by step and
/// without a clock of its own.
@MainActor
final class FakeMac: MeetingSyncTarget {
    let identity: MacIdentity
    let directory: URL
    let sync: MeetingSync
    var webhooks: WebhookState
    private(set) var folders: MeetingFolders
    /// Being transcribed again, with the names that the pass began with.
    private(set) var passes: [String: [SpeakerCue]] = [:]
    private let now: () -> Date
    private let config: R2ConnectionConfig
    private(set) var changes: [Set<String>] = []
    /// Whether the user has the sync on.
    var isOn = true

    static let receiver = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!

    var root: URL { directory.appendingPathComponent("meetings", isDirectory: true) }
    var folderStore: MeetingFolderStore { MeetingFolderStore(directory: directory) }

    init(_ name: String, in directory: URL, remote: R2RemoteStorage, bucketName: String = "test", now: @escaping () -> Date, downloadsAtOnce: Int = 1) throws {
        (identity, self.directory, self.now) = (MacIdentity(id: name + String(repeating: "x", count: 16 - name.count)), directory, now)
        config = R2ConnectionConfig(accountId: "a", bucket: bucketName, accessKeyId: "k", secretAccessKey: "s")
        let root = directory.appendingPathComponent("meetings", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        sync = MeetingSync(remote: remote, store: R2SyncQueueStore(directory: directory), meetingsRoot: root, folderStore: MeetingFolderStore(directory: directory),
                           mac: identity, macName: { "Mac \(name)" }, now: now, downloadsAtOnce: downloadsAtOnce, pause: { _ in })
        folders = MeetingFolderStore(directory: directory).load()
        webhooks = WebhookStore(directory: directory).load()
        if webhooks.endpoints.isEmpty {
            webhooks.endpoints = [WebhookEndpoint(id: Self.receiver, registeredAt: .distantPast, events: Set(WebhookEvent.allCases))]
        }
        sync.target = self
        webhooks.begin(places: sync.knownPlaces)
        sync.published = { [unowned self] news, contents in changeWebhooks { $0.published(news, in: contents, now: now()) } }
        sync.learned = { [unowned self] news in changeWebhooks { $0.learned(news) } }
        sync.forgotten = { [unowned self] ids in changeWebhooks { $0.forgetForGood(ids) } }
        for id in ids where record(id)?.state == .recording || record(id)?.state == .transcribing { settle(id, as: .interrupted) }
    }

    private func changeWebhooks(_ change: (inout WebhookState) -> Void) {
        change(&webhooks)
        WebhookStore(directory: directory).save(webhooks)
    }

    func run(isFull: Bool = false) async throws { try await sync.run(config, isFull: isFull) }

    // MARK: - MeetingSyncTarget

    func isBusy(_ id: String) -> Bool { passes[id] != nil }
    func meetingsChanged(_ ids: Set<String>) { changes.append(ids) }
    func foldersChanged(_ folders: MeetingFolders) { self.folders = folders }

    // MARK: - What is here

    func folder(_ id: String) -> URL { root.appendingPathComponent(id, isDirectory: true) }
    var ids: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted() }
    func record(_ id: String) -> MeetingRecord? { try? MeetingStore.readRecord(in: folder(id)) }
    func title(_ id: String) -> String? { record(id)?.title }
    func transcript(_ id: String) -> Transcript? { MeetingStore.readTranscript(in: folder(id)) }
    func hasAudio(_ id: String) -> Bool { MeetingStore.audioSize(in: folder(id)) != nil }
    func files(_ id: String) -> SyncedFiles {
        R2Layout.syncedMeetingFiles.reduce(into: [:]) { $0[$1] = try? Data(contentsOf: folder(id).appendingPathComponent($1)) }
    }
    /// Everybody named in any file.
    func people(_ id: String) -> Set<String> {
        Set(MeetingStore.readParticipants(in: folder(id)) + MeetingStore.readSpeakerCues(in: folder(id)).compactMap(\.name)
            + (transcript(id)?.segments.compactMap(\.name) ?? []))
    }

    // MARK: - What the user does

    /// Records a meeting in which `people` speak in turn and `silent` do not. `isOld` makes it as a
    /// version up to 0.10 did.
    @discardableResult
    func record(people: [String], silent: [String] = [], isOld: Bool = false, id: String? = nil, startedAt: Date? = nil, title: String? = nil,
                lasting seconds: TimeInterval = 60) throws -> String {
        // Whole seconds, as they are in the file.
        let startedAt = startedAt ?? Date(timeIntervalSince1970: now().timeIntervalSince1970.rounded(.down))
        var made = MeetingStore.makeID(startedAt: startedAt, on: identity)
        if isOld { made = String(made.dropLast(5)) }
        let (id, folder) = try MeetingStore.createFolder(id: id ?? made, in: root, avoiding: sync.deletedMeetings)
        try Data("audio of \(id)".utf8).write(to: folder.appendingPathComponent(MeetingStore.micFileName))
        try Data("mute".utf8).write(to: folder.appendingPathComponent(MeetingStore.micStateFileName))
        let record = MeetingRecord(id: id, state: .recording, startedAt: startedAt, endedAt: startedAt.addingTimeInterval(seconds), sampleRate: 48_000,
                                   devices: .init(mic: "Mic", system: "System"), recordedBy: isOld ? nil : identity.id)
        try MeetingStore.write(record, to: folder)
        let cues = people.enumerated().map { SpeakerCue(start: Double($0 * 10), end: Double($0 * 10 + 5), who: .person($1), source: .ax) }
        if !cues.isEmpty { try MeetingStore.writeSpeakerCues(cues, to: folder) }
        if !(people + silent).isEmpty { try MeetingStore.writeParticipants(silent + people, to: folder) }
        try MeetingStore.write(Self.text(id, cues, take: 0), record: record, to: folder)
        if let title { try MeetingStore.setTitle(title, in: folder) }
        settle(id, as: .done)
        return id
    }

    private static func text(_ id: String, _ cues: [SpeakerCue], take: Int) -> Transcript {
        Transcript(meetingId: id, pass: .final, model: "m", language: "ja", segments: cues.filter { $0.name != nil || $0.who == .unnamed }.flatMap { cue in
            (0...take % 2).map { TranscriptSegment(speaker: .other, start: cue.start + Double($0), end: cue.start + Double($0) + 1, text: "take \(take)", name: cue.name) }
        })
    }

    private func settle(_ id: String, as state: MeetingRecord.State) {
        guard var record = record(id) else { return }
        record.state = state
        sync.willChange(id)
        try? MeetingStore.write(record, to: folder(id))
        sync.changed(id)
    }

    func setTitle(_ title: String?, of id: String) throws {
        sync.willChange(id)
        try MeetingStore.setTitle(title, in: folder(id))
        sync.changed(id)
    }

    func rename(_ old: String, to new: String?, in id: String) throws {
        guard passes[id] == nil else { return }
        sync.willChange(id)
        try MeetingStore.renameSpeaker(old, to: new, in: folder(id))
        sync.changed(id)
    }

    func startPass(_ id: String) throws {
        guard passes[id] == nil, hasAudio(id), var record = record(id) else { return }
        passes[id] = MeetingStore.readSpeakerCues(in: folder(id))
        record.state = .transcribing
        sync.willChange(id)
        try MeetingStore.write(record, to: folder(id))
    }

    func endPass(_ id: String, take: Int) throws {
        guard let cues = passes[id], let record = record(id) else { return }
        try? MeetingStore.addSpeakerCues([SpeakerCue(start: Double(1000 + take), end: Double(1001 + take), who: .voice("v\(take)"), source: .voice)], to: folder(id))
        try MeetingStore.write(Self.text(id, cues, take: take), record: record, to: folder(id))
        passes[id] = nil
        settle(id, as: .done)
    }

    func changeFolders(_ change: (inout MeetingFolders) -> Void) throws {
        let old = folders
        change(&folders)
        try folderStore.save(folders)
        changeWebhooks { $0.moved(from: old, to: folders, now: now()) }
        sync.foldersChanged()
    }

    func delete(_ id: String) throws {
        guard passes[id] == nil else { return }
        try sync.willDelete(id, isOn: isOn)
        try MeetingStore.delete(folder(id))
        sync.didDelete(id)
        if folders.folder(of: id) != nil { try changeFolders { $0.move(id, to: nil) } }
    }
}

/// A Mac that still has version 0.10: it knows its own meetings only, and writes index.json and
/// folders.json as a whole.
@MainActor
struct OldMac {
    let directory: URL
    var pending: Set<String> = []
    var deletes: Set<String> = []

    var root: URL { directory.appendingPathComponent("meetings", isDirectory: true) }

    func upload(to bucket: FakeBucket, pass: @MainActor () async throws -> Void) async throws {
        for id in deletes.sorted() {
            for name in R2Layout.syncedMeetingFiles {
                try await pass()
                bucket.delete(R2Layout.objectKey(meetingId: id, fileName: name))
            }
        }
        for id in pending.sorted() {
            for name in R2Layout.syncedMeetingFiles {
                guard let data = try? Data(contentsOf: root.appendingPathComponent(id).appendingPathComponent(name)) else { continue }
                try await pass()
                _ = try bucket.put(data, at: R2Layout.objectKey(meetingId: id, fileName: name), condition: nil)
            }
        }
        let store = MeetingFolderStore(directory: directory)
        let folders = store.load()
        if let data = try? Data(contentsOf: store.file) {
            try await pass()
            _ = try bucket.put(data, at: R2Layout.foldersKey, condition: nil)
        }
        try await pass()
        let ids = ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).sorted()
        let index = R2Index(updatedAt: Date(timeIntervalSince1970: 0), folders: folders.folders.map { R2Folder(id: $0.id, name: $0.name) }, meetings: ids.compactMap { id in
            guard let record = try? MeetingStore.readRecord(in: root.appendingPathComponent(id)), record.state == .done else { return nil }
            return R2MeetingSummary(id: id, state: "done", startedAt: record.startedAt, endedAt: record.endedAt, title: record.title, folderId: folders.meetings[id])
        })
        _ = try bucket.put(try R2JSON.makeEncoder().encode(index), at: R2Layout.indexKey, condition: nil)
    }
}
