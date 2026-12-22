import Foundation
import KikitoriR2
import XCTest
@testable import Kikitori

private final class InMemoryCredentials: R2CredentialStorage, @unchecked Sendable {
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

    func putObject(config: R2ConnectionConfig, key: String, data: Data, contentType: String) async throws {
        if failNextPut {
            failNextPut = false
            throw R2Error.network("offline")
        }
        objects[key] = data
        putKeys.append(key)
    }

    func deleteObject(config: R2ConnectionConfig, key: String) async throws {
        objects.removeValue(forKey: key)
        deletedKeys.append(key)
    }

    func listAllObjects(config: R2ConnectionConfig, prefix: String?) async throws -> [R2ObjectSummary] {
        objects.keys.filter { prefix == nil || $0.hasPrefix(prefix!) }.sorted().map { R2ObjectSummary(key: $0, size: objects[$0]?.count ?? 0) }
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
        try MeetingStore.writeParticipants(["Participant B"], to: tempDir.appendingPathComponent("meetings/20261220-100000"))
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
        XCTAssertFalse(objects.values.contains { String(decoding: $0, as: UTF8.self).contains("Participant B") }, "who said nothing stays on this Mac")

        let index = try R2JSON.makeDecoder().decode(R2Index.self, from: try XCTUnwrap(objects["index.json"]))
        XCTAssertEqual(index.meetings.map(\.id), ["20261220-100000"])
        XCTAssertEqual(index.meetings.first?.title, "定例会議")
        XCTAssertEqual(index.meetings.first?.participants, ["Participant A"])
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

        try MeetingStore.delete(tempDir.appendingPathComponent("meetings/20261220-100000"))
        service.enqueueDelete("20261220-100000")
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
                foldersChanged: { folderChanges += 1 }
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
