import KikitoriR2
import XCTest
@testable import MeetingCore

private extension WebhookState {
    /// Without folders.
    mutating func published(_ meetings: [PublishedMeeting], now: Date) { published(R2Publication(uploaded: meetings), in: .init(meetings: [], hasAllMoves: true), now: now) }
    mutating func unpublished(_ id: String, now: Date) { published(R2Publication(deleted: [id]), in: .init(meetings: [], hasAllMoves: true), now: now) }
}

/// What is sent, to whom, and when, without a network.
final class WebhookTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private var state = WebhookState()

    override func setUp() { state = WebhookState() }

    @discardableResult
    private func register(_ events: Set<WebhookEvent> = Set(WebhookEvent.allCases), at date: Date? = nil) -> UUID {
        let endpoint = WebhookEndpoint(id: UUID(), registeredAt: date ?? start, events: events)
        state.endpoints.append(endpoint)
        return endpoint.id
    }

    private func meeting(_ id: String = "m1", _ content: String = "a", endedAfter: TimeInterval = 60, isFinal: Bool = true) -> PublishedMeeting {
        PublishedMeeting(id: id, endedAt: start.addingTimeInterval(endedAfter), content: content, isFinal: isFinal)
    }

    private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }
    private var line: [String] { state.deliveries.map { "\($0.event.rawValue) \($0.meetingId)" } }
    private func deliverAll() { for delivery in state.deliveries { state.finish(delivery.id, .delivered, now: at(100)) } }

    // MARK: - What Standard Webhooks says

    /// The sample of the libraries in github.com/standard-webhooks/standard-webhooks ("sign function works").
    func testTheSignatureIsThatOfTheSpecification() throws {
        let key = try WebhookKey("whsec_MfKQ9r8GKYqrTwjUPD8ILPZIo2LaLaSw")
        XCTAssertEqual(key.signature(id: "msg_p5jXN8AQM9LWM0D4loKWxJek", timestamp: 1_614_265_330, body: Data(#"{"test": 2432232314}"#.utf8)),
                       "v1,g0hM9SsE+OTPJTGt/tmIKtSyZlE3uFJELVlNIOLJ1OE=")
    }

    func testTheBodySaysTheKindTheTimeAndTheMeetingOnly() {
        let message = WebhookMessage(id: "msg_1", type: "meeting.uploaded", occurredAt: ISO8601DateFormatter().date(from: "2026-12-23T05:00:00Z")!, data: ["meetingId": "20261223-140000", "folderId": nil])
        XCTAssertEqual(String(decoding: message.body, as: UTF8.self),
                       #"{"type":"meeting.uploaded","timestamp":"2026-12-23T05:00:00Z","data":{"meetingId":"20261223-140000","folderId":null}}"#)
        XCTAssertEqual(String(decoding: WebhookMessage.test(at: start).body, as: UTF8.self), #"{"type":"webhook.test","timestamp":"2027-01-15T08:00:00Z","data":{}}"#)
    }

    func testARequestHasTheHeadersAndWithoutAKeyNoSignature() throws {
        var address = try WebhookAddress(url: "https://hooks.example.com/a?b=c")
        let message = WebhookMessage(id: "msg_1", type: "meeting.uploaded", occurredAt: start, data: ["meetingId": "m1"])
        var request = WebhookRequest.make(message, to: address, at: at(90))
        XCTAssertEqual(request.httpMethod, "POST")
        // Linux writes the names in capitals, which mean nothing in HTTP.
        XCTAssertEqual(request.allHTTPHeaderFields.map { Dictionary(uniqueKeysWithValues: $0.map { ($0.key.lowercased(), $0.value) }) },
                       ["content-type": "application/json", "webhook-id": "msg_1", "webhook-timestamp": "1800000090"])
        address.replaceKey(try WebhookKey("whsec_MfKQ9r8GKYqrTwjUPD8ILPZIo2LaLaSw"))
        request = WebhookRequest.make(message, to: address, at: at(90))
        XCTAssertTrue(request.value(forHTTPHeaderField: "webhook-signature")?.hasPrefix("v1,") == true)
    }

    // MARK: - What the user types

    func testOnlySecureURLsAndThisMacAreTaken() {
        for good in ["https://hooks.example.com/a/b?token=c", " https://example.com:8443/x\n", "HTTPS://EXAMPLE.COM", "http://localhost:8080/a", "http://127.0.0.1/a", "http://[::1]:9/a"] {
            XCTAssertNoThrow(try WebhookAddress(url: good), good)
        }
        for (bad, error) in [("http://example.com/a", WebhookInputError.notSecure), ("http://localhost.example.com", .notSecure), ("http://127.0.0.1.example.com", .notSecure),
                             ("http://192.168.0.2/a", .notSecure), ("ftp://example.com", .notAURL), ("example.com/a", .notAURL), ("https://", .notAURL), ("", .notAURL),
                             ("https://example.com/a b", .notAURL), ("whsec_MfKQ9r8GKYqrTwjUPD8ILPZIo2LaLaSw", .notAURL), ("file:///etc/hosts", .notAURL)] {
            XCTAssertThrowsError(try WebhookAddress(url: bad), bad) { XCTAssertEqual($0 as? WebhookInputError, error, bad) }
        }
    }

    func testAKeyOfAnotherShapeIsRefused() throws {
        let bytes = Data(repeating: 7, count: 32)
        XCTAssertEqual(try WebhookKey("whsec_" + bytes.base64EncodedString()).bytes, bytes)
        XCTAssertEqual(try WebhookKey(" whsec_" + bytes.base64EncodedString().replacingOccurrences(of: "=", with: "") + "\n").bytes, bytes, "without the padding")
        for (bad, error) in [("", WebhookInputError.notAKey), ("whsec_", .notAKey), ("MfKQ9r8GKYqrTwjUPD8ILPZIo2LaLaSw", .notAKey), ("whsk_" + bytes.base64EncodedString(), .notAKey),
                             ("whsec_あいう", .notAKey), ("whsec_MfKQ9r8G=KYqrTwjUPD8ILPZIo2LaLaSw", .notAKey), ("whsec_MfKQ9r8GKYqrTwjUPD8", .wrongKeyLength),
                             ("whsec_MfKQ9r8GKYqrTwjU", .wrongKeyLength), ("whsec_" + Data(count: 65).base64EncodedString(), .wrongKeyLength)] {
            XCTAssertThrowsError(try WebhookKey(bad), bad) { XCTAssertEqual($0 as? WebhookInputError, error, bad) }
        }
        let made = WebhookKey()
        XCTAssertEqual(try WebhookKey(made.text), made)
        XCTAssertNotEqual(made, WebhookKey())
    }

    func testTheHostShowsAndTheRestDoesNot() throws {
        var address = try WebhookAddress(url: "https://user:pass1@hooks.example.com:8443/secret1/secret2?token=secret3")
        address.replaceKey(WebhookKey())
        XCTAssertEqual(address.masked, "https://hooks.example.com:8443/••••••")
        XCTAssertEqual(try WebhookAddress(url: "http://[::1]:9/a").masked, "http://[::1]:9/••••••")
        for shown in ["\(address)", String(reflecting: address), "\(Optional(address) as Any)"] {
            XCTAssertFalse(shown.contains("example") || shown.contains("secret") || shown.contains("whsec"), "it must not show in a log")
        }
    }

    // MARK: - What is told

    func testAMeetingIsUploadedOnceAndThenUpdated() {
        register()
        state.published([meeting(isFinal: false)], now: at(61))
        XCTAssertEqual(line, [], "no final text yet")
        state.published([meeting("m1", "b")], now: at(70))
        XCTAssertEqual(line, ["meeting.uploaded m1"])
        XCTAssertEqual(state.deliveries.first?.nextAttempt, at(70))
        deliverAll()
        state.published([meeting("m1", "b")], now: at(80))
        XCTAssertEqual(line, [], "the same content, as when everything is synced again")
        state.published([meeting("m1", "c")], now: at(90))
        XCTAssertEqual(line, ["meeting.updated m1"])
    }

    func testChangesInAShortTimeAreToldOnceWhenTheyAreOver() throws {
        let id = register()
        state.published([meeting("m1", "a")], now: at(61))
        deliverAll()
        for (index, content) in ["b", "c", "d"].enumerated() { state.published([meeting("m1", content)], now: at(100 + 40 * Double(index))) }
        XCTAssertEqual(line, ["meeting.updated m1"])
        let endpoint = try XCTUnwrap(state.endpoints.first { $0.id == id })
        XCTAssertNil(state.nextDelivery(to: endpoint, now: at(239)))
        XCTAssertNotNil(state.nextDelivery(to: endpoint, now: at(240)))
    }

    func testMeetingsFromBeforeTheRegistrationAreNeverTold() {
        state.published([meeting("old", endedAfter: -10)], now: at(-5))
        let first = register()
        let second = register(at: at(1000))
        state.published([meeting("older", endedAfter: -100), meeting("old", "changed", endedAfter: -10)], now: at(1))
        state.unpublished("old", now: at(2))
        state.transcribed("older", endedAt: at(-100), folder: nil, now: at(3))
        XCTAssertEqual(line, [], "the first launch after an update sends old meetings to the bucket again")
        state.published([meeting("new", endedAfter: 500)], now: at(1100))
        XCTAssertEqual(state.deliveries.map(\.id.endpoint), [first])
        XCTAssertNotEqual(first, second)
    }

    func testEachReceiverGetsWhatItAskedForUnderOneID() {
        let all = register(), uploads = register([.uploaded]), deletions = register([.deleted])
        state.published([meeting()], now: at(61))
        XCTAssertEqual(Set(state.deliveries.map(\.id.endpoint)), [all, uploads])
        XCTAssertEqual(Set(state.deliveries.map(\.id.message)).count, 1)
        deliverAll()
        state.unpublished("m1", now: at(200))
        XCTAssertEqual(Set(state.deliveries.map(\.id.endpoint)), [all, deletions])
        state.unpublished("m1", now: at(201))
        XCTAssertEqual(state.deliveries.count, 2, "once")
        XCTAssertEqual(WebhookEndpoint(id: UUID(), registeredAt: start).events, [.uploaded], "what a new one gets")
    }

    func testADeletedMeetingIsNotAnnouncedAnyMore() {
        register()
        state.published([meeting("m1"), meeting("m2")], now: at(61))
        state.forget("m1")
        XCTAssertEqual(line, ["meeting.uploaded m2"])
        state.unpublished("m1", now: at(70))
        XCTAssertEqual(line, ["meeting.uploaded m2", "meeting.deleted m1"])
    }

    // MARK: - When it fails

    /// The seconds after the event at which it is tried when every attempt fails.
    func testAttemptsGetRarerAndEndAfterADay() throws {
        let id = register([.uploaded])
        state.published([meeting()], now: at(0))
        let delivery = try XCTUnwrap(state.deliveries.first)
        var now = start, tried: [TimeInterval] = []
        while let next = state.nextAttempt(without: []) {
            now = next
            tried.append(now.timeIntervalSince(start))
            state.finish(delivery.id, .failed(.status(500)), jitter: 1, now: now)
            XCTAssertLessThan(tried.count, 20)
        }
        XCTAssertEqual(tried, [0, 5, 305, 2105, 9305, 27_305, 63_305, 86_400])
        XCTAssertEqual(state.endpoints.first { $0.id == id }?.trouble, .init(failure: .status(500), gaveUp: true))
    }

    func testWhatWaitedThroughAClosedAppForADayIsGivenUp() {
        register([.uploaded])
        state.published([meeting()], now: at(0))
        state.dropExpired(now: at(80_000))
        XCTAssertEqual(line.count, 1)
        state.dropExpired(now: at(100_000))
        XCTAssertEqual(line.count, 0)
        XCTAssertEqual(state.endpoints[0].trouble, .init(failure: .notRunning, gaveUp: true))
    }

    func testRetryAfterHoldsBackEverythingForThatReceiver() throws {
        let slow = register([.uploaded]), other = register([.uploaded])
        state.published([meeting("m1")], now: at(0))
        let first = try XCTUnwrap(state.deliveries.first { $0.id.endpoint == slow })
        state.finish(first.id, .failed(.status(429), retryAfter: at(900)), now: at(1))
        state.published([meeting("m2")], now: at(2))
        func next(_ id: UUID, _ seconds: TimeInterval) -> String? { state.nextDelivery(to: state.endpoints.first { $0.id == id }!, now: at(seconds))?.meetingId }
        XCTAssertNil(next(slow, 899))
        XCTAssertEqual(next(slow, 900), "m1")
        XCTAssertEqual(next(other, 2), "m1")
        state.finish(first.id, .failed(.status(429), retryAfter: at(1e9)), now: at(900))
        XCTAssertEqual(state.endpoints[0].pausedUntil, at(900 + 86_400), "nobody can silence it for good")
        XCTAssertEqual(WebhookRequest.retryDate("120", now: start), at(120))
        XCTAssertEqual(WebhookRequest.retryDate("Fri, 15 Jan 2027 08:02:00 GMT", now: start), at(120))
        for bad in ["soon", "-5", "", "nan", "inf"] { XCTAssertNil(WebhookRequest.retryDate(bad, now: start), bad) }
    }

    func testGoneTurnsTheReceiverOffAndEmptiesItsLine() throws {
        let gone = register([.uploaded]), other = register([.uploaded])
        state.published([meeting("m1"), meeting("m2")], now: at(0))
        state.finish(try XCTUnwrap(state.deliveries.first { $0.id.endpoint == gone }).id, .failed(.status(410)), now: at(1))
        XCTAssertEqual(Set(state.deliveries.map(\.id.endpoint)), [other])
        XCTAssertEqual(state.endpoints.map(\.isOn), [false, true])
        state.published([meeting("m3")], now: at(2))
        XCTAssertFalse(state.deliveries.contains { $0.id.endpoint == gone })
    }

    func testWhatFailedGoesAtOnceWhenTheReceiverOrTheNetworkIsBack() throws {
        register([.uploaded])
        state.published([meeting("m1")], now: at(0))
        let first = state.deliveries[0].id
        for attempt in 0..<4 { state.finish(first, .failed(.offline), now: at(Double(attempt) * 1000)) }
        XCTAssertGreaterThan(try XCTUnwrap(state.nextAttempt(without: [])), at(8000))
        state.networkCameBack(now: at(4000))
        XCTAssertEqual(state.nextAttempt(without: []), at(4000))
        state.finish(first, .failed(.status(500)), now: at(4001))
        state.networkCameBack(now: at(4002))
        XCTAssertGreaterThan(try XCTUnwrap(state.nextAttempt(without: [])), at(4005), "the network was not the trouble")
        state.published([meeting("m2")], now: at(4003))
        state.finish(state.deliveries[1].id, .delivered, now: at(4004))
        XCTAssertEqual(state.nextAttempt(without: []), at(4004))
        XCTAssertNil(state.endpoints[0].trouble)
    }

    /// What v0.11.1 wrote: a receiver whose delivery failed once, and one that is off.
    func testReceiversFromBeforeTheLabelsKeepEverything() throws {
        let failing = "11111111-2222-3333-4444-555555555555", off = "66666666-7777-8888-9999-AAAAAAAAAAAA"
        let old = """
            {
              "bucket" : { "m1" : { "endedAt" : "2027-01-15T08:01:00Z", "told" : "b" } },
              "deliveries" : [
                {
                  "attempts" : 1, "event" : "meeting.updated", "failedOffline" : false,
                  "id" : { "endpoint" : "\(failing)", "message" : "msg_22b1f85371b04930a1a0464e52c2316e" },
                  "meetingId" : "m1", "nextAttempt" : "2027-01-15T08:05:05Z", "occurredAt" : "2027-01-15T08:03:20Z"
                }
              ],
              "endpoints" : [
                {
                  "events" : [ "meeting.updated" ], "id" : "\(failing)", "isOn" : true,
                  "pausedUntil" : "2027-01-15T08:06:40Z", "registeredAt" : "2027-01-15T08:00:00Z",
                  "trouble" : { "failure" : { "status" : { "_0" : 503 } }, "gaveUp" : false }
                },
                {
                  "events" : [ "meeting.uploaded" ], "id" : "\(off)", "isOn" : false,
                  "lastSentAt" : "2027-01-15T08:00:50Z", "registeredAt" : "2027-01-15T08:00:00Z"
                }
              ],
              "version" : 1
            }
            """
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-webhooks-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(old.utf8).write(to: directory.appendingPathComponent(WebhookStore.fileName))
        let store = WebhookStore(directory: directory)
        var state = store.load()
        state.begin(places: ["m1": "f1"])
        XCTAssertEqual(state.endpoints.map(\.folders), [nil, nil], "about all meetings, as before")
        XCTAssertEqual(state.deliveries.map(\.folder), ["f1"])
        XCTAssertEqual(state.endpoints, [
            WebhookEndpoint(id: UUID(uuidString: failing)!, registeredAt: at(0), isOn: true, events: [.updated], trouble: .init(failure: .status(503)), pausedUntil: at(400)),
            WebhookEndpoint(id: UUID(uuidString: off)!, registeredAt: at(0), isOn: false, events: [.uploaded], lastSentAt: at(50)),
        ])
        XCTAssertEqual(state.endpoints.map(\.label), [nil, nil])
        XCTAssertEqual(state.nextDelivery(to: state.endpoints[0], now: at(400))?.message.id, "msg_22b1f85371b04930a1a0464e52c2316e")
        let waiting = state.deliveries
        state.published([meeting("m1", "b")], now: at(500))
        XCTAssertEqual(state.deliveries, waiting, "the bucket is known too, so nothing is told twice")
        state.endpoints[1].setLabel("議事録の要約")
        store.save(state)
        XCTAssertEqual(store.load(), state)

        // The URL and the key are apart, in the keychain.
        let key = WebhookKey().text
        let saved = #"{"key":"\#(key.replacingOccurrences(of: "/", with: #"\/"#))","url":"https:\/\/hooks.example.com\/a?b=c"}"#
        let address = try JSONDecoder().decode(WebhookAddress.self, from: Data(saved.utf8))
        XCTAssertEqual(address.url.absoluteString, "https://hooks.example.com/a?b=c")
        XCTAssertEqual(address.key, key)
    }

    func testABlankLabelIsNone() {
        register()
        for (typed, label) in [(" 議事録の要約\n", "議事録の要約"), (" \u{3000}\n", nil), ("a b", "a b"), ("", nil)] as [(String, String?)] {
            state.endpoints[0].setLabel(typed)
            XCTAssertEqual(state.endpoints[0].label, label)
        }
    }

    func testTheFileKeepsEverythingAndABrokenOneIsMovedAside() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-webhooks-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WebhookStore(directory: directory)
        XCTAssertEqual(store.load(), WebhookState())
        register()
        state.published([meeting()], now: at(0))
        state.finish(state.deliveries[0].id, .failed(.status(503), retryAfter: at(30)), jitter: 1, now: at(1))
        store.save(state)
        XCTAssertEqual(store.load(), state)
        try Data("{".utf8).write(to: directory.appendingPathComponent(WebhookStore.fileName))
        XCTAssertEqual(store.load(), WebhookState())
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appendingPathComponent(WebhookStore.brokenFileName).path))
    }
}
