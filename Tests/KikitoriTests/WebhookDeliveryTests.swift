import AudioToolbox
import KikitoriR2
import SpeakerCues
import XCTest
@testable import Kikitori
@testable import MeetingCore

final class InMemoryWebhookAddresses: WebhookAddressStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [UUID: WebhookAddress] = [:]
    var isBroken = false
    var count: Int { lock.withLock { values.count } }
    func load(_ id: UUID) -> WebhookAddress? { lock.withLock { values[id] } }
    func save(_ address: WebhookAddress, for id: UUID) -> Bool { lock.withLock { if !isBroken { values[id] = address }; return !isBroken } }
    func delete(_ id: UUID) { lock.withLock { values[id] = nil } }
}

private final class InMemoryR2Keys: R2CredentialStorage, @unchecked Sendable {
    private var values: [R2KeychainStore.Account: String] = [:]
    func load(_ account: R2KeychainStore.Account) -> String? { values[account] }
    func exists(_ account: R2KeychainStore.Account) -> Bool { values[account] != nil }
    func save(_ value: String, for account: R2KeychainStore.Account) -> Bool { values[account] = value; return true }
    func delete(_ account: R2KeychainStore.Account) { values[account] = nil }
    func deleteAll() { values = [:] }
}

/// A clock the tests move on.
private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var offset: TimeInterval = 0
    var now: Date { Date().addingTimeInterval(lock.withLock { offset }) }
    func pass(_ seconds: TimeInterval) { lock.withLock { offset += seconds } }
}

/// Counts and answers what arrives at a receiver.
private final class Answers: @unchecked Sendable {
    private let lock = NSLock()
    private var next: [LocalServer.Response]
    init(_ next: [LocalServer.Response] = []) { self.next = next }
    /// The given answers in turn, and then 200.
    func take() -> LocalServer.Response { lock.withLock { next.isEmpty ? .init() : next.removeFirst() } }
}

private struct WritingTranscriber: Transcriber {
    let model = "sample"
    var words = "sample"
    var fails = false
    func prepare() async throws { if fails { throw TranscriptionError.modelFailed("sample") } }
    func transcribe(_ chunk: AudioChunk) async throws -> ChunkText { ChunkText(lines: [TimedText(text: words, start: 0, end: chunk.duration)]) }
}

/// Sends over HTTP to receivers on this Mac.
@MainActor
final class WebhookDeliveryTests: XCTestCase {
    private var root: URL!
    private var clock: Clock!
    private var addresses: InMemoryWebhookAddresses!

    override func setUp() async throws {
        continueAfterFailure = false
        root = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-webhook-delivery-\(UUID().uuidString)")
        clock = Clock()
        addresses = InMemoryWebhookAddresses()
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    /// A launch of the app over the same files and keychain.
    private func launch(timeout: TimeInterval = 5) -> WebhookService {
        let clock = clock!
        return WebhookService(store: WebhookStore(directory: root), addresses: addresses,
                              sender: HTTPWebhookSender(timeout: timeout, now: { clock.now }), now: { clock.now })
    }

    private func receiver(_ answers: LocalServer.Response...) throws -> LocalServer {
        let answers = Answers(answers)
        return try LocalServer { _ in answers.take() }
    }

    /// Tells of a final pass that has just ended, the shortest way to an event.
    private func happen(_ service: WebhookService, _ id: String = "20261223-140000") {
        let ended = clock.now.addingTimeInterval(1)
        service.listening(to: idleSync()).transcribedMeeting(MeetingRecord(id: id, state: .done, startedAt: ended, endedAt: ended, sampleRate: 48_000, devices: .init(mic: "", system: "")), nil)
    }

    private func idleSync() -> R2SyncService {
        R2SyncService(credentials: InMemoryR2Keys(), defaults: UserDefaults(suiteName: "app.kikitori.webhook.test")!, queueStore: R2SyncQueueStore(directory: root),
                      meetingsRoot: root.appendingPathComponent("meetings"), folderStore: MeetingFolderStore(directory: root))
    }

    @discardableResult
    private func register(_ service: WebhookService, _ url: String, _ events: Set<WebhookEvent> = [.transcribed]) throws -> UUID {
        try service.add(url: url)
        let id = try XCTUnwrap(service.state.endpoints.last?.id)
        service.setEvents(events, id)
        return id
    }

    private func wait(_ what: String, _ seconds: TimeInterval = 10, line: UInt = #line, until isTrue: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !isTrue(), Date() < end { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(isTrue(), what, line: line)
    }

    func testTheReceiverCanCheckTheSignature() async throws {
        let server = try receiver()
        let service = launch()
        let id = try register(service, server.url("/in/secret?token=a%2Fb"))
        let key = WebhookKey()
        try service.replaceKey(of: id, with: key)
        happen(service)
        try await wait("sent") { service.state.endpoints[0].lastSentAt != nil }
        let request = try XCTUnwrap(server.requests.first)
        XCTAssertEqual([request.method, request.path, request.query], ["POST", "/in/secret", "token=a%2Fb"])
        XCTAssertEqual(request.headers["content-type"], "application/json")
        let timestamp = try XCTUnwrap(request.headers["webhook-timestamp"].flatMap(Int.init))
        XCTAssertEqual(Double(timestamp), clock.now.timeIntervalSince1970, accuracy: 5)
        XCTAssertEqual(request.headers["webhook-signature"], key.signature(id: try XCTUnwrap(request.headers["webhook-id"]), timestamp: timestamp, body: request.body))
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: request.body) as? [String: Any])
        XCTAssertEqual(Set(body.keys), ["type", "timestamp", "data"])
        XCTAssertEqual(body["data"] as? [String: String?], ["meetingId": "20261223-140000", "folderId": nil])
        XCTAssertEqual(request.headers["user-agent"], "kikitori")
        XCTAssertEqual(server.requests.count, 1)
        XCTAssertEqual(service.state.deliveries, [])
    }

    func testAFailureIsSentAgainWithTheSameIDAndAFreshSignatureAlsoAfterARestart() async throws {
        let server = try receiver(.init(status: 500), .init(status: 404), .init(status: 503))
        var service: WebhookService? = launch()
        let id = try register(service!, server.url("/"))
        try service!.replaceKey(of: id, with: WebhookKey())
        happen(service!)
        try await wait("failed") { service!.state.deliveries.first?.attempts == 1 }
        XCTAssertEqual(service!.state.endpoints[0].trouble?.failure, .status(500))
        clock.pass(7)
        service!.sendDue()
        try await wait("failed again") { service!.state.deliveries.first?.attempts == 2 }
        // Quits, and comes back an hour later.
        service = nil
        clock.pass(3600)
        let next = launch()
        XCTAssertEqual(next.state.deliveries.first?.attempts, 2)
        next.sendDue()
        try await wait("failed once more") { next.state.deliveries.first?.attempts == 3 }
        clock.pass(3600)
        next.sendDue()
        try await wait("arrived") { next.state.deliveries.isEmpty }
        XCTAssertNil(next.state.endpoints[0].trouble)
        let seen = server.requests
        XCTAssertEqual(seen.count, 4)
        XCTAssertEqual(Set(seen.map { $0.headers["webhook-id"] }).count, 1)
        XCTAssertEqual(Set(seen.map(\.body)).count, 1)
        XCTAssertEqual(Set(seen.map { $0.headers["webhook-timestamp"] }).count, 4)
        XCTAssertEqual(Set(seen.map { $0.headers["webhook-signature"] }).count, 4)
    }

    /// Without the test moving it on: the service sets its own alarm.
    func testItTriesAgainByItself() async throws {
        let server = try receiver(.init(status: 500))
        let service = launch()
        try register(service, server.url("/"))
        happen(service)
        try await wait("arrived", 20) { service.state.deliveries.isEmpty }
        let times = server.requests.map(\.arrived)
        XCTAssertEqual(times.count, 2)
        XCTAssertGreaterThan(times[1].timeIntervalSince(times[0]), 4.9)
    }

    func testOfflineWaitsForTheNetwork() async throws {
        struct Offline: WebhookSending { func send(_ message: WebhookMessage, to address: WebhookAddress) async -> WebhookResult { .failed(.offline) } }
        let server = try receiver()
        let clock = clock!
        let offline = WebhookService(store: WebhookStore(directory: root), addresses: addresses, sender: Offline(), now: { clock.now })
        try register(offline, server.url("/"))
        happen(offline)
        try await wait("failed") { offline.state.deliveries.first?.failedOffline == true }
        let online = launch()
        online.sendDue()
        XCTAssertEqual(server.requests.count, 0, "it is not due yet")
        online.networkCameBack()
        try await wait("arrived") { online.state.deliveries.isEmpty }
        XCTAssertEqual(server.requests.count, 1)
    }

    func testASlowReceiverHoldsUpNobody() async throws {
        let slow = try receiver(.init(delay: 8), .init(delay: 8)), quick = try receiver()
        let service = launch(timeout: 3)
        try register(service, slow.url("/"))
        try register(service, quick.url("/"))
        let began = Date()
        happen(service, "m1")
        happen(service, "m2")
        XCTAssertLessThan(Date().timeIntervalSince(began), 1, "the app does not wait")
        try await wait("the quick one has both") { quick.requests.count == 2 }
        XCTAssertNil(service.state.endpoints[0].trouble, "while the slow one still has not answered")
        try await wait("the slow one timed out") { service.state.endpoints[0].trouble?.failure == .timedOut }
    }

    func testARedirectIsAFailureAndIsNotFollowed() async throws {
        let target = try receiver()
        let server = try receiver(.init(status: 307, headers: ["Location": target.url("/elsewhere")]), .init(status: 301, headers: ["Location": target.url("/elsewhere")]))
        let service = launch()
        try register(service, server.url("/"))
        for status in [307, 301] {
            happen(service, "m\(status)")
            try await wait("failed") { service.state.endpoints[0].trouble?.failure == .status(status) }
        }
        XCTAssertEqual(target.requests.count, 0)
    }

    func testTooManyRequestsWaitsAsLongAsItIsTold() async throws {
        let server = try receiver(.init(status: 429, headers: ["Retry-After": "600"]))
        let service = launch()
        try register(service, server.url("/"))
        happen(service, "m1")
        try await wait("failed") { service.state.endpoints[0].trouble != nil }
        happen(service, "m2")
        clock.pass(590)
        service.sendDue()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(server.requests.count, 1)
        clock.pass(11)
        service.sendDue()
        try await wait("both arrived") { service.state.deliveries.isEmpty }
        XCTAssertEqual(server.requests.count, 3)
    }

    func testGoneTurnsTheReceiverOff() async throws {
        let server = try receiver(.init(status: 410))
        let service = launch()
        let id = try register(service, server.url("/"))
        happen(service, "m1")
        try await wait("off") { !service.state.endpoints[0].isOn }
        happen(service, "m2")
        XCTAssertEqual(service.state.deliveries, [])
        service.setOn(true, id)
        XCTAssertNil(service.state.endpoints[0].trouble)
        happen(service, "m3")
        try await wait("back on") { service.state.endpoints[0].lastSentAt != nil }
        XCTAssertEqual(server.requests.count, 2)
    }

    func testNothingGoesToAReceiverThatIsRemovedOrOff() async throws {
        let server = try receiver(.init(status: 500), .init(status: 500), .init(delay: 0.5))
        let service = launch()
        let removed = try register(service, server.url("/removed")), off = try register(service, server.url("/off"))
        happen(service)
        try await wait("both failed") { service.state.deliveries.filter { $0.attempts == 1 }.count == 2 }
        service.remove(removed)
        service.setOn(false, off)
        XCTAssertEqual(service.state.deliveries, [])
        XCTAssertEqual(addresses.count, 1, "the URL left the keychain")
        service.setOn(true, off)
        clock.pass(90)
        service.sendDue()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(server.requests.count, 2)
        // Also when it is removed in the middle of an attempt.
        happen(service)
        try await wait("under way") { server.requests.count == 3 }
        service.remove(off)
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(service.state, launch().state)
        XCTAssertTrue(service.state.endpoints.isEmpty && service.state.deliveries.isEmpty)
    }

    func testATestGoesOutOnceAndSaysHowItWent() async throws {
        let server = try receiver(.init(status: 401), .init(status: 202))
        let service = launch()
        let id = try register(service, server.url("/"))
        service.setOn(false, id)
        await service.test(id)
        XCTAssertEqual(service.state.endpoints[0].trouble?.failure, .status(401))
        XCTAssertEqual(service.state.deliveries, [], "a test is not sent again")
        await service.test(id)
        XCTAssertNil(service.state.endpoints[0].trouble)
        XCTAssertNotNil(service.state.endpoints[0].lastSentAt)
        XCTAssertEqual(server.requests.map { String(decoding: $0.body, as: UTF8.self).contains(#""type":"webhook.test""#) }, [true, true])
    }

    func testALabelStaysOnThisMacAndSendsNothing() async throws {
        let server = try receiver(.init(status: 500))
        let service = launch()
        let id = try register(service, server.url("/"))
        try service.replaceKey(of: id, with: WebhookKey())
        happen(service)
        try await wait("failed") { service.state.deliveries.first?.attempts == 1 }
        // It is due, and only something else may send it.
        clock.pass(7)
        let before = service.state
        service.setLabel("sample-label 議事録", id)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(server.requests.count, 1)
        XCTAssertEqual(service.state.deliveries, before.deliveries)
        XCTAssertEqual(service.state.endpoints[0].trouble, before.endpoints[0].trouble)
        XCTAssertEqual(launch().state.endpoints[0].label, "sample-label 議事録", "it is there after a restart")

        service.sendDue()
        try await wait("arrived") { service.state.deliveries.isEmpty }
        await service.test(id)
        XCTAssertEqual(server.requests.count, 3)
        for request in server.requests {
            let sent = "\(request.path) \(request.query) \(request.headers) \(String(decoding: request.body, as: UTF8.self))"
            XCTAssertFalse(sent.contains("sample-label") || sent.contains("議事録") || sent.contains("%E8%AD%B0"), sent)
        }
    }

    func testTheSettingsRefuseWhatCannotWork() throws {
        let service = launch()
        let id = try register(service, "https://one.example.com/a")
        XCTAssertThrowsError(try service.add(url: "https://one.example.com/a")) { XCTAssertEqual($0 as? WebhookInputError, .alreadyThere) }
        XCTAssertThrowsError(try service.add(url: "http://one.example.com/a")) { XCTAssertEqual($0 as? WebhookInputError, .notSecure) }
        XCTAssertEqual(service.state.endpoints.count, 1)
        try service.replaceURL(of: id, with: "https://two.example.com/b")
        XCTAssertEqual(service.maskedURLs[id], "https://two.example.com/••••••")
        addresses.isBroken = true
        XCTAssertThrowsError(try service.add(url: "https://three.example.com")) { XCTAssertEqual($0 as? WebhookInputError, .notSaved) }
        XCTAssertEqual(service.state.endpoints.count, 1)
    }

    // MARK: - From a meeting to an agent that reads it

    /// The CLI, built from cli/, or nil on a Mac without Go.
    private static let cli: URL? = {
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-cli-\(ProcessInfo.processInfo.processIdentifier)")
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let go = Process()
        go.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        go.arguments = ["go", "build", "-o", output.path, "./cmd/kikitori"]
        go.currentDirectoryURL = repository.appendingPathComponent("cli")
        guard (try? go.run()) != nil else { return nil }
        go.waitUntilExit()
        return go.terminationStatus == 0 ? output : nil
    }()

    /// What an agent sees that runs the CLI the moment a webhook arrives.
    private nonisolated static func read(_ cli: URL, _ arguments: [String], endpoint: String) -> (status: Int32, output: String) {
        let run = Process(), pipe = Pipe()
        run.executableURL = cli
        run.arguments = arguments
        run.environment = ["KIKITORI_R2_ENDPOINT": endpoint, "KIKITORI_R2_ACCESS_KEY_ID": "ak", "KIKITORI_R2_SECRET_ACCESS_KEY": "sk", "HOME": NSTemporaryDirectory()]
        run.standardOutput = pipe
        run.standardError = FileHandle.nullDevice
        do { try run.run() } catch { return (-1, "") }
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        run.waitUntilExit()
        return (run.terminationStatus, String(decoding: output, as: UTF8.self))
    }

    private struct Sight: Sendable {
        let event: String, meeting: String, listed: Bool, transcript: String?
    }

    private final class Sights: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [Sight] = []
        var all: [Sight] { lock.withLock { values } }
        func add(_ sight: Sight) { lock.withLock { values.append(sight) } }
    }

    private func record(_ id: String, startedAt: Date) throws -> MeetingRecord {
        let folder = root.appendingPathComponent("meetings/\(id)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, rate) in [(MeetingStore.micFileName, 48_000), (MeetingStore.systemFileName, 48_000), (MeetingStore.micEchoCancelledFileName, 16_000)] {
            let file = try createMonoCAF(url: folder.appendingPathComponent(name), sampleRate: Double(rate))
            writeMono(file, (0..<2 * rate).map { index -> Float in
                let level: Float = index % rate < rate * 7 / 10 ? 0.2 : 0.0005
                return sin(Float(index) * 0.05) * level
            })
            ExtAudioFileDispose(file)
        }
        let record = MeetingRecord(id: id, state: .transcribing, startedAt: startedAt, endedAt: startedAt.addingTimeInterval(2), sampleRate: 48_000, devices: .init(mic: "Mic", system: "System"))
        try MeetingStore.write(record, to: folder)
        return record
    }

    func testAnAgentCanReadTheMeetingTheMomentItIsTold() async throws {
        guard let cli = Self.cli else {
            XCTAssertNil(ProcessInfo.processInfo.environment["CI"], "CI must not skip this")
            throw XCTSkip("no Go on the PATH that builds the CLI")
        }
        let bucket = try LocalBucket()
        let endpoint = bucket.endpoint
        let sights = Sights()
        let server = try LocalServer { request in
            struct Body: Decodable { struct Data: Decodable { let meetingId: String }; let type: String, data: Data }
            guard let body = try? JSONDecoder().decode(Body.self, from: request.body) else { return .init(status: 400) }
            let list = Self.read(cli, ["list-meetings", "--format", "json"], endpoint: endpoint)
            let transcript = Self.read(cli, ["get-meeting-transcript", body.data.meetingId, "--format", "json"], endpoint: endpoint)
            sights.add(Sight(event: body.type, meeting: body.data.meetingId, listed: list.output.contains("\"\(body.data.meetingId)\""), transcript: transcript.status == 0 ? transcript.output : nil))
            return .init()
        }
        let suite = "app.kikitori.webhook.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let folders = MeetingFolderStore(directory: root), meetings = root.appendingPathComponent("meetings")
        let sync = R2SyncService(credentials: InMemoryR2Keys(), defaults: defaults, queueStore: R2SyncQueueStore(directory: root), meetingsRoot: meetings, folderStore: folders)
        let webhooks = launch()
        var transcriber = WritingTranscriber()
        let library = MeetingLibrary(root: meetings, folderStore: folders, syncHooks: webhooks.listening(to: sync), makeTranscriber: { .success(transcriber) })

        // A meeting from before the registration, which goes to the bucket only now.
        let old = "20261220-100000", new = "20261223-140000"
        library.recordingEnded(try record(old, startedAt: clock.now.addingTimeInterval(-3600)), live: nil, transcriber: .success(transcriber))
        await library.finalPassEnded(old)
        await sync.verifyAndSave(endpoint: endpoint, bucket: "", accessKeyId: "ak", secretAccessKey: "sk")
        XCTAssertEqual(sync.connectionState, .connected)
        try register(webhooks, server.url("/hook"), Set(WebhookEvent.allCases))
        sync.settings.enabled = true
        sync.checkEverything()
        try await wait("the old one is up") { bucket.keys.contains("meetings/\(old)/transcript.json") && !sync.isSyncing && !sync.queue.hasPendingWork }

        // The final pass fails, so the bucket gets a meeting without its text.
        transcriber.fails = true
        library.recordingEnded(try record(new, startedAt: clock.now.addingTimeInterval(1)), live: nil, transcriber: .success(transcriber))
        try await wait("it is up without a text") { bucket.keys.contains("meetings/\(new)/meeting.json") && !sync.isSyncing && !sync.queue.hasPendingWork }
        XCTAssertEqual(sights.all.count, 0)

        // Then it works, but the bucket is away for a while.
        (transcriber.fails, transcriber.words) = (false, "first words")
        bucket.setDown(true)
        library.retranscribe(try XCTUnwrap(library.items.first { $0.id == new }))
        try await wait("written on this Mac") { sights.all.map(\.event) == ["meeting.transcribed"] }
        try await wait("the upload failed") { sync.lastError != nil && !sync.isSyncing }
        XCTAssertEqual(sights.all.count, 1, "nothing is said of the bucket yet")
        bucket.setDown(false)
        await sync.flush()
        try await wait("uploaded") { sights.all.count == 2 }
        XCTAssertEqual(sights.all[1].event, "meeting.uploaded")
        XCTAssertTrue(sights.all[1].listed)
        XCTAssertTrue(sights.all[1].transcript?.contains("first words") == true)

        // Everything again, as 今すぐ同期 does.
        sync.checkEverything()
        try await wait("synced") { !sync.isSyncing && !sync.queue.hasPendingWork }
        // Two changes in a row.
        library.rename(try XCTUnwrap(library.items.first { $0.id == new }), to: "Sample one")
        try await wait("synced") { !sync.isSyncing && !sync.queue.hasPendingWork }
        library.rename(try XCTUnwrap(library.items.first { $0.id == new }), to: "Sample two")
        try await wait("synced") { !sync.isSyncing && !sync.queue.hasPendingWork }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(sights.all.count, 2, "it may change again")
        clock.pass(61)
        webhooks.sendDue()
        try await wait("updated") { sights.all.count == 3 }
        XCTAssertEqual(sights.all[2].event, "meeting.updated")

        // Transcribed again.
        transcriber.words = "second words"
        library.retranscribe(try XCTUnwrap(library.items.first { $0.id == new }))
        try await wait("written on this Mac") { sights.all.count == 4 }
        try await wait("synced") { !sync.isSyncing && !sync.queue.hasPendingWork }
        clock.pass(61)
        webhooks.sendDue()
        try await wait("updated") { sights.all.count == 5 }
        XCTAssertEqual(sights.all[4].event, "meeting.updated")
        XCTAssertTrue(sights.all[4].transcript?.contains("second words") == true)

        library.delete(library.items)
        try await wait("deleted") { sights.all.count == 6 }
        XCTAssertEqual(sights.all[5].event, "meeting.deleted")
        XCTAssertFalse(sights.all[5].listed)
        XCTAssertNil(sights.all[5].transcript)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(sights.all.map(\.meeting), Array(repeating: new, count: 6), "never the old one")
        XCTAssertEqual(Set(server.requests.compactMap { $0.headers["webhook-id"] }).count, 6)
    }

    /// A receiver from before folders could be chosen, which then hears of one folder only.
    func testAReceiverHearsOfItsFolder() async throws {
        let bucket = try LocalBucket(), server = try receiver()
        let suite = "app.kikitori.webhook.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let meetings = root.appendingPathComponent("meetings"), folders = MeetingFolderStore(directory: root)
        let sync = R2SyncService(credentials: InMemoryR2Keys(), defaults: defaults, queueStore: R2SyncQueueStore(directory: root), meetingsRoot: meetings, folderStore: folders)
        let webhooks = launch()
        let library = MeetingLibrary(root: meetings, folderStore: folders, syncHooks: webhooks.listening(to: sync), makeTranscriber: { .success(WritingTranscriber()) })
        await sync.verifyAndSave(endpoint: bucket.endpoint, bucket: "", accessKeyId: "ak", secretAccessKey: "sk")
        sync.settings.enabled = true
        func synced(line: UInt = #line) async throws { try await wait("synced", line: line) { !sync.isSyncing && !sync.queue.hasPendingWork } }
        func told() throws -> [[String?]] {
            try server.requests.map { request in
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: request.body) as? [String: Any])
                let data = try XCTUnwrap(body["data"] as? [String: Any])
                return [body["type"], data["meetingId"], data["previousFolderId"], data["folderId"]].map { $0 as? String }
            }
        }

        // It ended before the receiver came.
        let old = "20261220-100000"
        library.recordingEnded(try record(old, startedAt: clock.now.addingTimeInterval(-3600)), live: nil, transcriber: .success(WritingTranscriber()))
        await library.finalPassEnded(old)
        let (a, b) = ("f-a", "f-b")
        library.updateFolders { folders in
            folders.create(named: "Folder A", id: a)
            folders.create(named: "Folder B", id: b)
        }
        try await synced()
        let id = try register(webhooks, server.url("/"), Set(WebhookEvent.allCases))
        try webhooks.replaceKey(of: id, with: WebhookKey())
        webhooks.setLabel("sample-label", id)
        let (address, before) = (addresses.load(id), webhooks.state.endpoints[0])
        webhooks.setFolders([a], id)
        XCTAssertEqual(addresses.load(id), address)
        XCTAssertEqual([webhooks.state.endpoints[0].label, webhooks.name(of: id)], [before.label, "sample-label"])
        XCTAssertEqual(webhooks.state.endpoints[0].events, before.events)

        func move(to folder: String?) async throws {
            library.updateFolders { $0.move(old, to: folder) }
            try await synced()
            clock.pass(61)
            webhooks.sendDue()
        }
        try await move(to: b)
        try await move(to: a)
        try await wait("in") { server.requests.count == 1 }
        library.rename(try XCTUnwrap(library.items.first), to: "Sample one")
        try await synced()
        clock.pass(61)
        webhooks.sendDue()
        try await wait("updated") { server.requests.count == 2 }
        library.updateFolders { $0.delete(a) }
        try await synced()
        clock.pass(61)
        webhooks.sendDue()
        try await wait("out") { server.requests.count == 3 }
        library.delete(library.items)
        try await synced()
        // One that is deleted out of the folder.
        let new = "20261223-140000", c = "f-c"
        library.updateFolders { $0.create(named: "Folder C", id: c) }
        webhooks.setFolders([c], id)
        library.updateFolders { $0.move(new, to: c) }
        library.recordingEnded(try record(new, startedAt: clock.now.addingTimeInterval(1)), live: nil, transcriber: .success(WritingTranscriber()))
        try await wait("up") { server.requests.count == 5 }
        try await synced()
        library.delete(library.items)
        try await wait("deleted") { server.requests.count == 6 }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(try told(), [["meeting.moved", old, b, a], ["meeting.updated", old, nil, a], ["meeting.moved", old, a, nil],
                                    ["meeting.transcribed", new, nil, c], ["meeting.uploaded", new, nil, c], ["meeting.deleted", new, nil, c]])
        XCTAssertEqual(webhooks.state.deliveries, [])
        for request in server.requests { XCTAssertFalse(String(decoding: request.body, as: UTF8.self).contains("Folder A"), "only the ID goes out") }
    }

    /// Made-up secrets, looked for in everything the app wrote or sent elsewhere.
    func testTheURLAndTheKeyStayInTheKeychain() async throws {
        let bucket = try LocalBucket()
        let server = try receiver(.init(status: 500, body: Data("echo-of-the-answer".utf8)), .init(status: 302, headers: ["Location": "/pathsecret9"]))
        let suite = "app.kikitori.webhook.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let meetings = root.appendingPathComponent("meetings"), folders = MeetingFolderStore(directory: root)
        let sync = R2SyncService(credentials: InMemoryR2Keys(), defaults: defaults, queueStore: R2SyncQueueStore(directory: root), meetingsRoot: meetings, folderStore: folders)
        let webhooks = launch()
        let library = MeetingLibrary(root: meetings, folderStore: folders, syncHooks: webhooks.listening(to: sync), makeTranscriber: { .success(WritingTranscriber()) })
        await sync.verifyAndSave(endpoint: bucket.endpoint, bucket: "", accessKeyId: "ak", secretAccessKey: "sk")
        sync.settings.enabled = true
        let id = try register(webhooks, server.url("/pathsecret1?token=querysecret1"), Set(WebhookEvent.allCases))
        let key = WebhookKey()
        try webhooks.replaceKey(of: id, with: key)
        // And one that cannot be reached, whose error in the system's words has the URL.
        try register(webhooks, "http://127.0.0.1:1/pathsecret2?token=querysecret2", Set(WebhookEvent.allCases))
        let meeting = "20261223-140000"
        library.recordingEnded(try record(meeting, startedAt: clock.now.addingTimeInterval(1)), live: nil, transcriber: .success(WritingTranscriber()))
        try await wait("tried") { server.requests.count >= 2 && !sync.isSyncing }
        await webhooks.test(id)
        await library.export(try XCTUnwrap(library.items.first), to: root.appendingPathComponent("export.zip"))

        let files = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]))
            .compactMap { $0 as? URL }.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true }
        XCTAssertTrue(files.contains { $0.lastPathComponent == WebhookStore.fileName } && files.contains { $0.lastPathComponent == "export.zip" })
        var written = try files.map { try Data(contentsOf: $0) } + bucket.contents
        written.append(Data("\(defaults.dictionaryRepresentation()) \(UserDefaults.standard.dictionaryRepresentation())".utf8))
        written.append(Data("\(webhooks.state) \(webhooks.maskedURLs) \(webhooks.state.endpoints.compactMap(\.trouble?.failure.reason))".utf8))
        for secret in ["pathsecret", "querysecret", "echo-of-the-answer", key.text, String(key.text.dropFirst(WebhookKey.prefix.count))] {
            for data in written where data.range(of: Data(secret.utf8)) != nil { XCTFail("a secret is in what the app wrote") }
        }
    }
}
