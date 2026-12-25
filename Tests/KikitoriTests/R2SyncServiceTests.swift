import Foundation
import KikitoriR2
import XCTest
@testable import Kikitori
@testable import MeetingCore

final class InMemoryCredentials: R2CredentialStorage, @unchecked Sendable {
    var values: [R2KeychainStore.Account: String] = [:]
    func load(_ account: R2KeychainStore.Account) -> String? { values[account] }
    func exists(_ account: R2KeychainStore.Account) -> Bool { values[account] != nil }
    @discardableResult
    func save(_ value: String, for account: R2KeychainStore.Account) -> Bool {
        values[account] = value
        return true
    }
    func delete(_ account: R2KeychainStore.Account) { values.removeValue(forKey: account) }
    func deleteAll() { values.removeAll() }
}

private actor FakeR2Remote: R2RemoteStorage {
    var objects: [String: Data] = [:]
    var failNextPut = false
    var failVerify = false
    var lastVerifiedConfig: R2ConnectionConfig?
    var deletedKeys: [String] = []
    var putKeys: [String] = []
    private var duringPut: (key: String, change: @MainActor @Sendable () -> Void)?

    /// Runs `change` once, after the data of `key` was read and before its upload ends.
    func onNextPut(of key: String, _ change: @escaping @MainActor @Sendable () -> Void) { duringPut = (key, change) }
    func setFailNextPut(_ value: Bool) { failNextPut = value }
    func setFailVerify(_ value: Bool) { failVerify = value }
    func snapshotObjects() -> [String: Data] { objects }
    func snapshotLastVerified() -> R2ConnectionConfig? { lastVerifiedConfig }

    func verifyConnection(config: R2ConnectionConfig) async throws {
        if failVerify {
            throw R2Error.s3Unauthorized(status: 403, bucket: config.bucket)
        }
        lastVerifiedConfig = config
    }

    func putObject(config: R2ConnectionConfig, key: String, data: Data, contentType: String, condition: R2WriteCondition) async throws -> String {
        if failNextPut {
            failNextPut = false
            throw R2Error.network("offline")
        }
        if let (awaited, change) = duringPut, awaited == key {
            duringPut = nil
            await change()
        }
        if case .has(let etag) = condition, objects[key]?.md5 != etag { throw R2Error.changedMeanwhile }
        if condition == .isAbsent, objects[key] != nil { throw R2Error.changedMeanwhile }
        objects[key] = data
        putKeys.append(key)
        return data.md5
    }

    func getObject(config: R2ConnectionConfig, key: String, unlessETag: String?, largest: Int) async throws -> R2Reading {
        guard let data = objects[key] else { return .missing }
        return data.md5 == unlessETag ? .unchanged : .found(R2Object(data: data, etag: data.md5))
    }

    func deleteObject(config: R2ConnectionConfig, key: String) async throws {
        objects.removeValue(forKey: key)
        deletedKeys.append(key)
    }

    func listAllObjects(config: R2ConnectionConfig, prefix: String?) async throws -> [R2ObjectSummary] {
        objects.keys.filter { prefix == nil || $0.hasPrefix(prefix!) }.sorted().map { R2ObjectSummary(key: $0, size: objects[$0]?.count ?? 0, etag: objects[$0]?.md5) }
    }
}

final class R2SyncServiceTests: XCTestCase {
    private var tempDir: URL!
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-r2-test-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        suiteName = "app.kikitori.r2.test.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDir)
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func writeMeeting(id: String, state: MeetingRecord.State, title: String? = nil, withAudio: Bool = true, withTranscript: Bool = true) throws {
        let folder = tempDir.appendingPathComponent("meetings/\(id)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let record = MeetingRecord(
            id: id,
            state: state,
            startedAt: ISO8601DateFormatter().date(from: "2026-12-20T01:00:00Z")!,
            endedAt: state == .done ? ISO8601DateFormatter().date(from: "2026-12-20T01:30:00Z") : nil,
            sampleRate: 48000,
            devices: .init(mic: "Mic", system: "System"),
            title: title
        )
        try MeetingStore.write(record, to: folder)
        if let title { try MeetingStore.setTitle(title, in: folder) }
        if withTranscript {
            let transcript = Transcript(
                meetingId: id,
                pass: .final,
                model: "whisper-large-v3-turbo",
                language: "ja",
                segments: [TranscriptSegment(speaker: .other, start: 1, end: 4, text: "テスト", name: "Participant A")]
            )
            try MeetingStore.write(transcript, record: record, to: folder)
        }
        if withAudio {
            try Data([1, 2, 3]).write(to: folder.appendingPathComponent(MeetingStore.micFileName))
            try Data([4, 5, 6]).write(to: folder.appendingPathComponent(MeetingStore.systemFileName))
            try Data([7, 8, 9]).write(to: folder.appendingPathComponent(MeetingStore.micEchoCancelledFileName))
        }
    }

    func testQueueDeduplicatesAndKeepsUpsertDeleteMutuallyExclusive() {
        var queue = R2SyncQueueState()
        queue.enqueueUpsert("m1")
        queue.enqueueUpsert("m1")
        XCTAssertEqual(queue.pendingUpserts, ["m1"])
        XCTAssertTrue(queue.indexDirty)

        queue.enqueueDelete("m1")
        XCTAssertEqual(queue.pendingUpserts, [])
        XCTAssertEqual(queue.pendingDeletes, ["m1"])

        queue.enqueueUpsert("m1")
        XCTAssertEqual(queue.pendingUpserts, ["m1"])
        XCTAssertEqual(queue.pendingDeletes, [])
    }

    /// The meetings of people do not stay in a cache, and an old answer is never taken for a new one.
    func testEveryReadAsksTheBucket() async throws {
        let bucket = try LocalBucket()
        let endpoint = try XCTUnwrap(R2ParsedEndpoint.parse(bucket.endpoint))
        let config = R2ConnectionConfig(accountId: "", bucket: LocalBucket.name, accessKeyId: "k", secretAccessKey: "s", customEndpoint: endpoint.baseEndpoint)
        let remote = LiveR2RemoteStorage()
        func read() async throws -> R2Reading { try await remote.getObject(config: config, key: "index.json", unlessETag: nil, largest: 1000) }
        func write(_ text: String, _ condition: R2WriteCondition) async throws -> String {
            try await remote.putObject(config: config, key: "index.json", data: Data(text.utf8), contentType: "application/json", condition: condition)
        }
        let first = try await write("{}", .isAbsent)
        for _ in 0..<3 {
            let reading = try await read()
            XCTAssertEqual(reading, .found(R2Object(data: Data("{}".utf8), etag: first)))
        }
        try await remote.deleteObject(config: config, key: "index.json")
        let none = try await read()
        XCTAssertEqual(none, .missing)
        let second = try await write("[]", .isAbsent)
        let reading = try await read()
        XCTAssertEqual(reading, .found(R2Object(data: Data("[]".utf8), etag: second)))
        XCTAssertFalse(bucket.server.requests.contains { $0.method == "GET" && $0.headers["if-none-match"] != nil }, "only the sync itself asks for changes")
    }

    @MainActor
    func testVerifyExtractsAccountAndBucketFromEndpointURL() async {
        let remote = FakeR2Remote()
        let creds = InMemoryCredentials()
        let service = R2SyncService(
            remote: remote,
            credentials: creds,
            defaults: defaults,
            queueStore: R2SyncQueueStore(directory: tempDir),
            meetingsRoot: tempDir.appendingPathComponent("meetings"),
            folderStore: MeetingFolderStore(directory: tempDir)
        )

        await service.verifyAndSave(
            endpoint: "https://acct-123.eu.r2.cloudflarestorage.com/my-bucket",
            bucket: "",
            accessKeyId: "ak-1",
            secretAccessKey: "sk-1"
        )

        XCTAssertEqual(service.connectionState, .connected)
        XCTAssertTrue(service.isConfigured)
        XCTAssertEqual(service.settings.accountId, "acct-123")
        XCTAssertEqual(service.settings.bucket, "my-bucket")
        XCTAssertEqual(service.settings.jurisdiction, .eu)
        XCTAssertEqual(service.settings.endpoint, "https://acct-123.eu.r2.cloudflarestorage.com")
        let verified = await remote.snapshotLastVerified()
        XCTAssertEqual(verified?.bucket, "my-bucket")
        XCTAssertEqual(verified?.accountId, "acct-123")
    }

    @MainActor
    func testLegacyAPITokenConfigIsTreatedAsUnconfiguredUntilReconfigured() async {
        defaults.set(true, forKey: R2SettingsStore.enabledKey)
        defaults.set("acct-old", forKey: R2SettingsStore.accountIdKey)
        defaults.set("old-bucket", forKey: R2SettingsStore.bucketKey)
        defaults.set("user", forKey: R2SettingsStore.tokenKindKey)

        let remote = FakeR2Remote()
        let creds = InMemoryCredentials()
        creds.save("old-api-token", for: .legacyApiToken)
        creds.save("derived-ak", for: .accessKeyId)
        creds.save("derived-sk", for: .secretAccessKey)

        let service = R2SyncService(
            remote: remote,
            credentials: creds,
            defaults: defaults,
            queueStore: R2SyncQueueStore(directory: tempDir),
            meetingsRoot: tempDir.appendingPathComponent("meetings"),
            folderStore: MeetingFolderStore(directory: tempDir)
        )

        XCTAssertTrue(service.needsReconfiguration)
        XCTAssertFalse(service.isConfigured)

        // Saving new bucket-scoped credentials removes legacy token and clears flag.
        await service.verifyAndSave(
            endpoint: "https://acct-new.r2.cloudflarestorage.com/new-bucket",
            bucket: "",
            accessKeyId: "new-ak",
            secretAccessKey: "new-sk"
        )

        XCTAssertFalse(service.needsReconfiguration)
        XCTAssertTrue(service.isConfigured)
        XCTAssertFalse(creds.exists(.legacyApiToken))
        XCTAssertEqual(creds.load(.accessKeyId), "new-ak")
        XCTAssertEqual(defaults.string(forKey: R2SettingsStore.tokenKindKey), R2SettingsStore.bucketScopedTokenKind)
    }

    @MainActor
    func testSyncUploadsOnlyLightweightFilesAndExcludesAudioAndInProgress() async throws {
        try writeMeeting(id: "20261220-100000", state: .done, title: "定例会議", withAudio: true, withTranscript: true)
        try writeMeeting(id: "20261220-110000", state: .recording, title: "録音中", withAudio: true, withTranscript: false)
        var terms = TermList()
        terms.add(try XCTUnwrap(Term(written: "Norvexa")))
        try TermStore(directory: tempDir).save(terms)

        let remote = FakeR2Remote()
        let creds = InMemoryCredentials()
        let service = R2SyncService(
            remote: remote,
            credentials: creds,
            defaults: defaults,
            queueStore: R2SyncQueueStore(directory: tempDir),
            meetingsRoot: tempDir.appendingPathComponent("meetings"),
            folderStore: MeetingFolderStore(directory: tempDir)
        )

        await service.verifyAndSave(
            endpoint: "https://acct-1.r2.cloudflarestorage.com/kikitori-meetings",
            bucket: "",
            accessKeyId: "ak-1",
            secretAccessKey: "sk-1"
        )
        service.settings.enabled = true
        service.enqueueUpsert("20261220-100000")
        service.enqueueUpsert("20261220-110000")
        await service.flush()

        let objects = await remote.snapshotObjects()
        XCTAssertFalse(objects.values.contains { String(decoding: $0, as: UTF8.self).contains("Norvexa") }, "the terms stay on this Mac")
        XCTAssertNotNil(objects["meetings/20261220-100000/meeting.json"])
        XCTAssertNotNil(objects["meetings/20261220-100000/transcript.json"])
        XCTAssertNotNil(objects["meetings/20261220-100000/transcript.md"])
        XCTAssertNotNil(objects["index.json"])
        XCTAssertFalse(objects.keys.contains { $0.hasSuffix(".caf") })
        XCTAssertFalse(objects.keys.contains { $0.hasPrefix("meetings/20261220-110000/") })
        XCTAssertNil(objects["meetings/20261220-100000/participants.json"], "a meeting without the file, such as an old one")

        let index = try R2JSON.makeDecoder().decode(R2Index.self, from: try XCTUnwrap(objects["index.json"]))
        XCTAssertEqual(index.meetings.map(\.id), ["20261220-100000"])
        XCTAssertEqual(index.meetings.first?.title, "定例会議")
        XCTAssertEqual(index.meetings.first?.participants, ["Participant A"])
    }

    // MARK: - Those who said nothing

    private let meetingId = "20261220-100000"
    private var participantsKey: String { "meetings/\(meetingId)/participants.json" }

    /// A meeting where Participant A spoke, and Participant B and Participant C did not.
    private func writeMeetingWithSilentPeople() throws {
        try writeMeeting(id: meetingId, state: .done, title: "定例会議")
        try MeetingStore.writeParticipants(["Participant B", "Participant A", "Participant C"], to: tempDir.appendingPathComponent("meetings/\(meetingId)"))
    }

    @MainActor
    private func makeService(_ remote: FakeR2Remote, isOn: Bool = true) async -> R2SyncService {
        let service = R2SyncService(
            remote: remote, credentials: InMemoryCredentials(), defaults: defaults, queueStore: R2SyncQueueStore(directory: tempDir),
            meetingsRoot: tempDir.appendingPathComponent("meetings"), folderStore: MeetingFolderStore(directory: tempDir))
        await service.verifyAndSave(endpoint: "https://acct-1.r2.cloudflarestorage.com/kikitori-meetings", bucket: "", accessKeyId: "ak-1", secretAccessKey: "sk-1")
        service.settings.enabled = isOn
        return service
    }

    @MainActor
    private func makeLibrary(_ service: R2SyncService) -> MeetingLibrary {
        let library = MeetingLibrary(root: tempDir.appendingPathComponent("meetings"), folderStore: MeetingFolderStore(directory: tempDir), syncHooks: service.hooks)
        library.refresh()
        return library
    }

    /// Waits until everything in line is sent, also what the hooks and a running upload started.
    @MainActor
    private func sendAll(_ service: R2SyncService) async throws {
        for _ in 0..<500 where service.isSyncing || service.queue.hasPendingWork {
            await service.flush()
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertFalse(service.isSyncing || service.queue.hasPendingWork)
    }

    private func indexed(_ remote: FakeR2Remote) async throws -> [String]? {
        let data = await remote.snapshotObjects()["index.json"]
        return try R2JSON.makeDecoder().decode(R2Index.self, from: XCTUnwrap(data)).meetings.first?.participants
    }

    /// The names of participants.json in the bucket.
    private func sent(_ remote: FakeR2Remote) async throws -> [String] {
        let data = await remote.snapshotObjects()[participantsKey]
        return try JSONDecoder().decode(CallParticipants.self, from: XCTUnwrap(data)).names
    }

    private func isAnywhere(_ name: String, in remote: FakeR2Remote) async -> Bool {
        await remote.snapshotObjects().values.contains { String(decoding: $0, as: UTF8.self).contains(name) }
    }

    @MainActor
    func testThoseWhoSaidNothingAreSentCorrectedAndRemoved() async throws {
        try writeMeetingWithSilentPeople()
        let remote = FakeR2Remote()
        let service = await makeService(remote)
        let library = makeLibrary(service)
        service.enqueueUpsert(meetingId)
        try await sendAll(service)
        var (names, inIndex) = (try await sent(remote), try await indexed(remote))
        XCTAssertEqual(names, ["Participant B", "Participant A", "Participant C"])
        XCTAssertEqual(inIndex, ["Participant A", "Participant B", "Participant C"], "those who spoke come first")

        let item = try XCTUnwrap(library.items.first)
        _ = library.renameSpeaker("Participant B", to: "Participant D", in: item)
        try await sendAll(service)
        (names, inIndex) = (try await sent(remote), try await indexed(remote))
        XCTAssertEqual(names, ["Participant D", "Participant A", "Participant C"])
        XCTAssertEqual(inIndex, ["Participant A", "Participant D", "Participant C"])
        var remains = await isAnywhere("Participant B", in: remote)
        XCTAssertFalse(remains)

        _ = library.renameSpeaker("Participant C", to: nil, in: item)
        try await sendAll(service)
        remains = await isAnywhere("Participant C", in: remote)
        XCTAssertFalse(remains, "nowhere in the bucket")

        library.delete([item])
        try await sendAll(service)
        let keys = await remote.snapshotObjects().keys.sorted()
        XCTAssertEqual(keys, ["deleted/\(meetingId).json", "index.json"])
        remains = await isAnywhere("Participant", in: remote)
        XCTAssertFalse(remains)
    }

    @MainActor
    func testNobodyIsSentWhileTheSyncIsOff() async throws {
        try writeMeetingWithSilentPeople()
        let remote = FakeR2Remote()
        let service = await makeService(remote, isOn: false)
        service.start()
        let library = makeLibrary(service)
        _ = library.renameSpeaker("Participant B", to: nil, in: try XCTUnwrap(library.items.first))
        await service.flush()
        try await Task.sleep(for: .milliseconds(50))
        let objects = await remote.snapshotObjects()
        XCTAssertTrue(objects.isEmpty)
    }

    @MainActor
    func testMeetingsOfAVersionThatDidNotSendThemAreSentOnce() async throws {
        try writeMeetingWithSilentPeople()
        // As the older version left it, with nothing to send.
        try Data(#"{"version":1,"pendingUpserts":[],"pendingDeletes":[],"foldersDirty":false,"indexDirty":false,"lastSyncedAt":"2026-12-20T02:00:00Z"}"#.utf8)
            .write(to: R2SyncQueueStore(directory: tempDir).file)
        let remote = FakeR2Remote()
        let service = await makeService(remote)
        XCTAssertNotNil(service.lastSyncedAt, "the older file is still read")
        await service.flush()
        let names = try await sent(remote)
        XCTAssertEqual(names.count, 3)
        let puts = await remote.putKeys.count
        await makeService(remote).flush()
        let later = await remote.putKeys.count
        XCTAssertEqual(later, puts, "only once")
    }

    /// The change comes after the file it changes was read.
    @MainActor
    func testANameRemovedDuringAnUploadDoesNotStay() async throws {
        for key in [participantsKey, "index.json"] {
            try writeMeetingWithSilentPeople()
            let remote = FakeR2Remote()
            let service = await makeService(remote)
            let library = makeLibrary(service)
            let item = try XCTUnwrap(library.items.first)
            await remote.onNextPut(of: key) { _ = library.renameSpeaker("Participant C", to: nil, in: item) }
            service.enqueueUpsert(meetingId)
            try await sendAll(service)
            let remains = await isAnywhere("Participant C", in: remote)
            XCTAssertFalse(remains, "removed while \(key) was sent")
        }
    }

    @MainActor
    func testOfflineFailureRetainsQueueAndRetrySucceeds() async throws {
        try writeMeeting(id: "20261220-100000", state: .done, title: "会議A")

        let remote = FakeR2Remote()
        await remote.setFailNextPut(true)
        let creds = InMemoryCredentials()
        let queueStore = R2SyncQueueStore(directory: tempDir)
        let service = R2SyncService(
            remote: remote,
            credentials: creds,
            defaults: defaults,
            queueStore: queueStore,
            meetingsRoot: tempDir.appendingPathComponent("meetings"),
            folderStore: MeetingFolderStore(directory: tempDir)
        )

        await service.verifyAndSave(
            endpoint: "https://acct-1.r2.cloudflarestorage.com/kikitori-meetings",
            bucket: "",
            accessKeyId: "ak-1",
            secretAccessKey: "sk-1"
        )
        service.settings.enabled = true
        service.enqueueUpsert("20261220-100000")
        await service.flush()

        XCTAssertEqual(service.queue.pendingUpserts, ["20261220-100000"])
        XCTAssertNotNil(service.lastError)
        XCTAssertEqual(queueStore.load().pendingUpserts, ["20261220-100000"], "persisted on disk")

        await service.flush()
        XCTAssertTrue(service.queue.pendingUpserts.isEmpty)
        XCTAssertNil(service.lastError)
        let objects = await remote.snapshotObjects()
        XCTAssertNotNil(objects["meetings/20261220-100000/meeting.json"])
    }

    @MainActor
    func testDeleteSyncRemovesRemoteObjectsAndUpdatesIndex() async throws {
        try writeMeeting(id: "20261220-100000", state: .done, title: "会議A")

        let remote = FakeR2Remote()
        let creds = InMemoryCredentials()
        let service = R2SyncService(
            remote: remote,
            credentials: creds,
            defaults: defaults,
            queueStore: R2SyncQueueStore(directory: tempDir),
            meetingsRoot: tempDir.appendingPathComponent("meetings"),
            folderStore: MeetingFolderStore(directory: tempDir)
        )

        await service.verifyAndSave(
            endpoint: "https://acct-1.r2.cloudflarestorage.com/kikitori-meetings",
            bucket: "",
            accessKeyId: "ak-1",
            secretAccessKey: "sk-1"
        )
        service.settings.enabled = true
        service.enqueueUpsert("20261220-100000")
        await service.flush()

        try service.hooks.willDeleteMeeting("20261220-100000")
        try MeetingStore.delete(tempDir.appendingPathComponent("meetings/20261220-100000"))
        service.hooks.deleteMeeting("20261220-100000")
        await service.flush()

        let objects = await remote.snapshotObjects()
        XCTAssertFalse(objects.keys.contains { $0.hasPrefix("meetings/20261220-100000/") })
        let index = try R2JSON.makeDecoder().decode(R2Index.self, from: try XCTUnwrap(objects["index.json"]))
        XCTAssertTrue(index.meetings.isEmpty)
    }

    @MainActor
    func testMeetingLibraryFiresSyncHooksOnMutations() throws {
        try writeMeeting(id: "20261220-100000", state: .done, title: "前")
        var upserts: [String] = []
        var deletes: [String] = []
        var folderChanges = 0

        let library = MeetingLibrary(
            root: tempDir.appendingPathComponent("meetings"),
            folderStore: MeetingFolderStore(directory: tempDir),
            syncHooks: MeetingSyncHooks(
                upsertMeeting: { upserts.append($0) },
                deleteMeeting: { deletes.append($0) },
                foldersChanged: { _, _ in folderChanges += 1 }
            )
        )
        library.refresh()
        let item = try XCTUnwrap(library.items.first)

        library.rename(item, to: "後")
        _ = library.renameSpeaker("Participant A", to: "Participant B", in: item)
        library.updateFolders { _ = $0.create(named: "定例") }
        library.delete([item])

        XCTAssertEqual(upserts, ["20261220-100000", "20261220-100000"])
        XCTAssertEqual(folderChanges, 1)
        XCTAssertEqual(deletes, ["20261220-100000"])
    }
}
