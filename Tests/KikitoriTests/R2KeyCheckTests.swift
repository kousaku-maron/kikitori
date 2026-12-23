import KikitoriR2
import XCTest
@testable import Kikitori
@testable import MeetingCore

/// 「接続を検証して保存」 and 「今すぐ同期」 with keys that may not do everything, against a bucket on this Mac.
@MainActor
final class R2KeyCheckTests: XCTestCase {
    private var root: URL!
    private var defaults: UserDefaults!
    private var suite: String!
    private var bucket: LocalBucket!
    private let keys = InMemoryCredentials()

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-key-check-\(UUID().uuidString)")
        suite = "app.kikitori.key-check.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        bucket = try LocalBucket()
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }

    private func makeSync() -> R2SyncService {
        R2SyncService(credentials: keys, defaults: defaults, queueStore: R2SyncQueueStore(directory: root),
                      meetingsRoot: root.appendingPathComponent("meetings"), folderStore: MeetingFolderStore(directory: root))
    }

    private nonisolated static func refused(_ code: String, status: Int = 403) -> LocalServer.Response {
        .init(status: status, body: Data("<Error><Code>\(code)</Code><Message>private words</Message></Error>".utf8))
    }

    private nonisolated static let readOnly: LocalBucket.Rule = { $0.method == "GET" ? $1() : refused("AccessDenied") }

    /// Checks a new key while an older one is stored, and returns what the settings say.
    private func check(_ rule: @escaping LocalBucket.Rule) async throws -> (message: String?, sync: R2SyncService) {
        keys.values = [.accessKeyId: "old-id", .secretAccessKey: "old-secret"]
        let sync = makeSync()
        sync.settings = R2SettingsSnapshot(enabled: false, accountId: "", bucket: "old-bucket", endpoint: "http://127.0.0.1:9")
        let before = sync.settings
        bucket.setRule(rule)
        await sync.verifyAndSave(endpoint: bucket.endpoint, bucket: "", accessKeyId: "new-id", secretAccessKey: "new-secret")
        guard case .failed(let message) = sync.connectionState else {
            XCTAssertEqual(sync.connectionState, .connected)
            XCTAssertEqual(keys.values, [.accessKeyId: "new-id", .secretAccessKey: "new-secret"])
            XCTAssertEqual(sync.settings.bucket, LocalBucket.name)
            return (nil, sync)
        }
        XCTAssertEqual(keys.values, [.accessKeyId: "old-id", .secretAccessKey: "old-secret"], "the stored key stays")
        XCTAssertEqual(sync.settings, before)
        XCTAssertTrue(sync.isConfigured)
        for secret in ["new-id", "new-secret", "old-id", "old-secret", "private words"] { XCTAssertFalse(message.contains(secret), message) }
        return (message, sync)
    }

    func testAKeyThatReadsAndWritesIsSavedAndLeavesNothing() async throws {
        let message = try await check { $1() }.message
        XCTAssertNil(message)
        XCTAssertEqual(bucket.keys, [])
        XCTAssertTrue(bucket.server.requests.contains { $0.method == "PUT" })
    }

    func testAKeyThatOnlyReadsIsNotSaved() async throws {
        let message = try await check(Self.readOnly).message
        XCTAssertEqual(message, "この鍵には書き込みの権限がありません。Object Read & Write のトークンを使ってください。")
        XCTAssertEqual(bucket.keys, [])
    }

    func testAKeyThatCannotDeleteIsNotSaved() async throws {
        let message = try await check { $0.method == "DELETE" ? Self.refused("AccessDenied") : $1() }.message
        XCTAssertEqual(message, "この鍵には削除の権限がありません。Object Read & Write のトークンを使ってください。")
        XCTAssertEqual(bucket.keys.map { $0.hasPrefix(R2Layout.checkPrefix) }, [true])
    }

    func testTheKeyOfAnotherBucketIsNotSaved() async throws {
        let message = try await check { _, _ in Self.refused("AccessDenied") }.message
        XCTAssertEqual(message, "この鍵ではバケット「\(LocalBucket.name)」を読めません。トークンの対象バケットと、バケット名を確認してください。")
        XCTAssertFalse(bucket.server.requests.contains { $0.method == "PUT" })
    }

    func testAWrongKeyIsNotTakenForAMissingPermission() async throws {
        for (code, status, part) in [("SignatureDoesNotMatch", 403, "署名が合いません"), ("Unauthorized", 401, "この鍵を受け付けません"), ("RequestTimeTooSkewed", 403, "時計がずれている")] {
            let message = try await check { _, _ in Self.refused(code, status: status) }.message
            XCTAssertTrue(try XCTUnwrap(message).contains(part), message ?? "")
        }
    }

    func testABrokenConnectionSavesNothing() async throws {
        // The object is written, and only the answer is lost.
        var message = try await check { request, carryOut in
            var answer = carryOut()
            answer.isLost = request.method == "PUT"
            return answer
        }.message
        XCTAssertTrue(try XCTUnwrap(message).hasPrefix("R2 に通信できませんでした"), message ?? "")
        XCTAssertEqual(bucket.keys, [], "it goes when the network is back")

        // From the write on, nothing gets through.
        message = try await check { request, carryOut in
            guard request.method != "GET" || !request.query.isEmpty else { return .init(isLost: true) }
            var answer = carryOut()
            answer.isLost = request.method != "GET"
            return answer
        }.message
        XCTAssertTrue(try XCTUnwrap(message).hasPrefix("R2 に通信できませんでした"), message ?? "")
    }

    /// Saved by a version that only listed the bucket.
    func testTheSyncTellsHowToReplaceAKeyThatOnlyReads() async throws {
        keys.values = [.accessKeyId: "old-id", .secretAccessKey: "old-secret"]
        bucket.setRule(Self.readOnly)
        let folder = root.appendingPathComponent("meetings/20261220-100000")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try MeetingStore.write(MeetingRecord(id: "20261220-100000", state: .done, startedAt: Date(timeIntervalSince1970: 1_797_700_000), endedAt: Date(timeIntervalSince1970: 1_797_701_000),
                                             sampleRate: 48_000, devices: .init(mic: "Mic", system: "System")), to: folder)
        let sync = makeSync()
        let endpoint = try XCTUnwrap(R2ParsedEndpoint.parse(bucket.endpoint))
        sync.settings = R2SettingsSnapshot(enabled: true, accountId: "", bucket: LocalBucket.name, endpoint: endpoint.baseEndpoint)
        await sync.flush()
        XCTAssertEqual(sync.lastError, "この鍵には書き込みの権限がありません。Object Read & Write のトークンを使ってください。")
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("meeting.json").path))

        // With a key that writes, the message goes and the meeting is sent.
        bucket.setRule { $1() }
        await sync.verifyAndSave(endpoint: bucket.endpoint, bucket: "", accessKeyId: "new-id", secretAccessKey: "new-secret")
        XCTAssertEqual(sync.connectionState, .connected)
        for _ in 0..<200 where bucket.keys.isEmpty || sync.isSyncing { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNil(sync.lastError)
        XCTAssertEqual(bucket.keys, ["index.json", "meetings/20261220-100000/meeting.json"])
    }
}
