import Foundation
import KikitoriR2
import XCTest
@testable import Kikitori

private final class InMemoryCredentials: R2CredentialStorage, @unchecked Sendable {
    var values: [R2KeychainStore.Account: String] = [:]
    func load(_ account: R2KeychainStore.Account) -> String? { values[account] }
    func exists(_ account: R2KeychainStore.Account) -> Bool { values[account] != nil }
    func save(_ value: String, for account: R2KeychainStore.Account) -> Bool {
        values[account] = value
        return true
    }
    func deleteAll() { values.removeAll() }
}

private actor FakeR2Remote: R2RemoteStorage {
    var objects: [String: Data] = [:]
    var failNextPut = false
    var deletedKeys: [String] = []
    var putKeys: [String] = []

    func setFailNextPut(_ value: Bool) { failNextPut = value }
    func snapshotObjects() -> [String: Data] { objects }
    func snapshotDeleted() -> [String] { deletedKeys }
    func snapshotPuts() -> [String] { putKeys }

    func verifyAndResolve(apiToken: String, preferredAccountId: String?, preferredBucket: String?, jurisdiction: R2Jurisdiction, customEndpoint: String?) async throws -> R2ConnectionResult {
        R2ConnectionResult(
            tokenKind: .userToken,
            tokenId: "tok-1",
            accounts: [R2Account(id: "acct-1", name: "Test Account")],
            selectedAccount: R2Account(id: "acct-1", name: "Test Account"),
            buckets: [R2Bucket(name: "kikitori-meetings", jurisdiction: "default")],
            selectedBucket: preferredBucket ?? "kikitori-meetings",
            bucketListAvailable: true,
            s3Verified: true,
            derivedAccessKeyId: "tok-1",
            derivedSecretAccessKey: R2Crypto.sha256Hex(apiToken)
        )
    }

    func verifyManualS3(config: R2ConnectionConfig) async throws -> R2ConnectionResult {
        R2ConnectionResult(tokenKind: .manualS3, selectedAccount: R2Account(id: config.accountId, name: config.accountId), selectedBucket: config.bucket, s3Verified: true)
    }

    func createBucket(name: String, accountId: String, token: String) async throws -> R2Bucket {
        R2Bucket(name: name, jurisdiction: "default")
    }

    func listBuckets(accountId: String, token: String) async -> Result<[R2Bucket], R2Error> {
        .success([R2Bucket(name: "kikitori-meetings")])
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
    func testSyncUploadsOnlyLightweightFilesAndExcludesAudioAndInProgress() async throws {
        try writeMeeting(id: "20261220-100000", state: .done, title: "定例会議", withAudio: true, withTranscript: true)
        try writeMeeting(id: "20261220-110000", state: .recording, title: "録音中", withAudio: true, withTranscript: false)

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

        await service.verifyAndSaveToken("cf-token")
        service.settings.enabled = true
        service.enqueueUpsert("20261220-100000")
        service.enqueueUpsert("20261220-110000")
        await service.flush()

        let objects = await remote.snapshotObjects()
        XCTAssertNotNil(objects["meetings/20261220-100000/meeting.json"])
        XCTAssertNotNil(objects["meetings/20261220-100000/transcript.json"])
        XCTAssertNotNil(objects["meetings/20261220-100000/transcript.md"])
        XCTAssertNotNil(objects["index.json"])
        XCTAssertFalse(objects.keys.contains { $0.hasSuffix(".caf") })
        XCTAssertFalse(objects.keys.contains { $0.hasPrefix("meetings/20261220-110000/") })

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

        await service.verifyAndSaveToken("cf-token")
        service.settings.enabled = true
        service.enqueueUpsert("20261220-100000")
        await service.flush()

        XCTAssertEqual(service.queue.pendingUpserts, ["20261220-100000"])
        XCTAssertNotNil(service.lastError)
        XCTAssertEqual(queueStore.load().pendingUpserts, ["20261220-100000"], "persisted on disk")

        // Retry after network comes back.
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

        await service.verifyAndSaveToken("cf-token")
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
