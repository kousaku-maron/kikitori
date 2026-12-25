import KikitoriR2
import XCTest
@testable import MeetingCore

/// Who is told about the meetings of which folder, without a network.
final class WebhookFolderTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private var state = WebhookState()
    private var folders = MeetingFolders()
    /// The meetings in the bucket, and when they ended.
    private var there: [String: Date] = [:]

    override func setUp() {
        (state, folders, there) = (WebhookState(), MeetingFolders(), [:])
        for name in ["A", "B", "C"] { folders.create(named: "Folder \(name)", id: name) }
        state.begin(places: [:])
    }

    private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    @discardableResult
    private func register(_ chosen: Set<String>?, _ events: Set<WebhookEvent> = Set(WebhookEvent.allCases), at seconds: TimeInterval = 0) -> UUID {
        var endpoint = WebhookEndpoint(id: UUID(), registeredAt: at(seconds), events: [])
        endpoint.listen(to: events, in: chosen, now: at(seconds))
        state.endpoints.append(endpoint)
        return endpoint.id
    }

    /// What the user does on this Mac.
    private func change(_ seconds: TimeInterval, _ change: (inout MeetingFolders) -> Void) {
        let old = folders
        change(&folders)
        state.moved(from: old, to: folders, now: at(seconds))
    }

    /// The sync is done.
    private func sync(_ seconds: TimeInterval, _ uploaded: [String: String] = [:], endedAt: TimeInterval? = nil, deleted: [String] = [], hasAllMoves: Bool = true) {
        for id in uploaded.keys where there[id] == nil { there[id] = at(endedAt ?? seconds - 1) }
        deleted.forEach { there[$0] = nil }
        let news = R2Publication(uploaded: uploaded.sorted { $0.key < $1.key }.map { PublishedMeeting(id: $0, endedAt: there[$0]!, content: $1, isFinal: true) }, deleted: deleted)
        let list = there.map { R2MeetingSummary(id: $0, state: "done", startedAt: $1, endedAt: $1, folderId: folders.folder(of: $0)?.id, pass: "final") }
        state.published(news, in: .init(meetings: list, hasAllMoves: hasAllMoves), now: at(seconds))
    }

    private func move(_ id: String, to folder: String?, _ seconds: TimeInterval) {
        change(seconds) { $0.move(id, to: folder) }
        sync(seconds)
    }

    private func line(_ id: UUID? = nil) -> [String] {
        state.deliveries.filter { $0.id.endpoint == id ?? state.endpoints[0].id }.map { delivery in
            let place = delivery.move.map { "\($0.from ?? "-")>\(delivery.folder ?? "-")" } ?? delivery.folder ?? "-"
            return "\(delivery.event.rawValue.dropFirst("meeting.".count)) \(delivery.meetingId) \(place)"
        }
    }

    private func deliverAll(_ seconds: TimeInterval) {
        for delivery in state.deliveries {
            state.began(delivery.id)
            state.finish(delivery.id, .delivered, now: at(seconds))
        }
    }

    private func body(_ delivery: WebhookDelivery) throws -> [String: String?] {
        let body = try JSONSerialization.jsonObject(with: delivery.message.body) as? [String: Any]
        return try XCTUnwrap(body?["data"] as? [String: Any]).mapValues { $0 as? String }
    }

    func testAMoveNamesBothFoldersByTheirIDsOnly() throws {
        register(nil)
        sync(10, ["m1": "a"])
        XCTAssertEqual(try body(state.deliveries[0]), ["meetingId": "m1", "folderId": nil])
        deliverAll(11)
        move("m1", to: "A", 20)
        XCTAssertEqual(try body(state.deliveries[0]), ["meetingId": "m1", "folderId": "A", "previousFolderId": nil])
        XCTAssertEqual(state.deliveries[0].message.type, "meeting.moved")
        XCTAssertFalse(String(decoding: state.deliveries[0].message.body, as: UTF8.self).contains("Folder A"))
        deliverAll(100)
        sync(110, ["m1": "b"])
        XCTAssertEqual(try body(state.deliveries[0]), ["meetingId": "m1", "folderId": "A"])
        deliverAll(200)
        sync(210, deleted: ["m1"])
        XCTAssertEqual(try body(state.deliveries[0]), ["meetingId": "m1", "folderId": "A"], "where it was")
    }

    func testMovesInAShortTimeAreToldOnceAndOneBackNotAtAll() {
        let id = register(nil)
        sync(10, ["m1": "a"])
        deliverAll(11)
        move("m1", to: "A", 20)
        move("m1", to: "B", 50)
        XCTAssertEqual(line(), ["moved m1 ->B"])
        XCTAssertNil(state.nextDelivery(to: state.endpoints[0], now: at(109)))
        XCTAssertNotNil(state.nextDelivery(to: state.endpoints[0], now: at(110)))
        move("m1", to: nil, 60)
        XCTAssertEqual(line(id), [])
        change(70) { $0.move("m1", to: "A") }
        change(71) { $0.move("m1", to: nil) }
        sync(72)
        XCTAssertEqual(line(), [])
    }

    func testChosenFoldersHearOnlyOfWhatComesAndGoes() {
        let (one, two, all) = (register(["A"]), register(["A", "B"]), register(nil))
        sync(10, ["m1": "a", "m2": "a"])
        XCTAssertEqual([line(one), line(two)], [[], []], "in no folder")
        deliverAll(11)
        move("m1", to: "C", 20)
        XCTAssertEqual([line(one), line(two), line(all)], [[], [], ["moved m1 ->C"]])
        deliverAll(100)
        move("m1", to: "A", 110)
        XCTAssertEqual([line(one), line(two)], [["moved m1 C>A"], ["moved m1 C>A"]])
        deliverAll(200)
        move("m1", to: "B", 210)
        XCTAssertEqual([line(one), line(two)], [["moved m1 A>B"], ["moved m1 A>B"]])
        deliverAll(300)
        move("m1", to: "C", 310)
        XCTAssertEqual([line(one), line(two)], [[], ["moved m1 B>C"]])
    }

    func testOtherEventsComeOnlyFromTheChosenFolders() {
        register(["A"])
        change(5) { folders in ["in", "gone"].forEach { folders.move($0, to: "A") }; folders.move("out", to: "B") }
        sync(10, ["in": "a", "out": "a", "none": "a", "gone": "a"])
        XCTAssertEqual(line(), ["uploaded gone A", "uploaded in A"], "that it is there says that it is in the folder too")
        deliverAll(11)
        for (id, folder) in [("in", "A"), ("out", "B"), ("none", nil)] as [(String, String?)] { state.transcribed(id, endedAt: at(10), folder: folder, now: at(20)) }
        sync(21, ["in": "b", "out": "b", "none": "b"])
        XCTAssertEqual(line(), ["transcribed in A", "updated in A"])
        deliverAll(100)
        sync(110, deleted: ["gone", "out", "none"])
        XCTAssertEqual(line(), ["deleted gone A"])
    }

    func testWhatWaitsForAMeetingThatLeftTheFolderIsNotSent() {
        let (chosen, all) = (register(["A"]), register(nil))
        change(5) { $0.move("m1", to: "A") }
        sync(10, ["m1": "a"])
        move("m1", to: "B", 20)
        XCTAssertEqual(line(chosen), ["moved m1 A>B"])
        XCTAssertEqual(line(all), ["uploaded m1 B", "moved m1 A>B"], "with the folder of now")
        state.endpoints[1].listen(to: Set(WebhookEvent.allCases), in: ["C"], now: at(30))
        state.dropUnwanted()
        XCTAssertEqual(line(all), [], "nor what the receiver no longer asks for")
    }

    /// An attempt that failed may have arrived, so the receiver must hear that the meeting left again.
    func testAMoveThatMayHaveArrivedIsTakenBack() {
        let (one, all) = (register(["A"]), register(nil))
        sync(10, ["m1": "a"])
        deliverAll(11)
        move("m1", to: "A", 20)
        for delivery in state.deliveries { state.began(delivery.id); state.finish(delivery.id, .failed(.timedOut), now: at(80)) }
        // Which makes the attempts start again at 0.
        state.addressChanged(one, now: at(81))
        move("m1", to: nil, 90)
        XCTAssertEqual([line(one), line(all)], [["moved m1 A>-"], ["moved m1 A>-"]])
        // It left, may have come back, and is somewhere else now.
        deliverAll(200)
        move("m1", to: "A", 210)
        deliverAll(300)
        move("m1", to: "B", 310)
        for delivery in state.deliveries { state.began(delivery.id) }
        move("m1", to: "C", 320)
        XCTAssertEqual([line(one), line(all)], [["moved m1 A>C"], ["moved m1 B>C"]])
    }

    func testADeletedFolderLetsItsMeetingsGoAndSaysNothingMore() {
        let id = register(["A"])
        change(5) { folders in ["m1", "m2"].forEach { folders.move($0, to: "A") } }
        sync(10, ["m1": "a", "m2": "a", "m3": "a"])
        deliverAll(11)
        change(20) { $0.delete("A") }
        sync(21)
        XCTAssertEqual(line().sorted(), ["moved m1 A>-", "moved m2 A>-"])
        deliverAll(100)
        XCTAssertEqual(state.endpoints[0].folders, ["A"], "it does not go back to all")
        sync(110, ["m1": "b", "new": "a"], deleted: ["m2"])
        move("m3", to: "B", 120)
        XCTAssertEqual(line(id), [])
    }

    func testAMeetingDeletedRightAfterItLeftIsToldAsGone() {
        let (one, other, all) = (register(["A"]), register(["B"]), register(nil))
        change(5) { $0.move("m1", to: "A") }
        sync(10, ["m1": "a"])
        deliverAll(11)
        move("m1", to: "B", 20)
        // As the library does.
        change(30) { $0.move("m1", to: nil) }
        state.forget("m1")
        sync(31, deleted: ["m1"])
        XCTAssertEqual([line(one), line(other), line(all)], [["moved m1 A>B"], ["deleted m1 B"], ["deleted m1 B"]])
        XCTAssertNil(state.moving)
    }

    func testOldMeetingsAreToldOnlyFromTheirMoveOn() {
        change(-50) { folders in ["in", "stays"].forEach { folders.move($0, to: "A") } }
        sync(-40, ["in": "a", "stays": "a", "old": "a"], endedAt: -100)
        // Moved here, but not in the bucket yet, when the receiver is registered.
        change(-1) { $0.move("late", to: "A") }
        let (chosen, all) = (register(["A"]), register(nil))
        sync(5, ["late": "a"], endedAt: -100)
        sync(10, ["stays": "b", "old": "b"])
        XCTAssertEqual([line(chosen), line(all)], [[], []], "what was there is not news")
        move("old", to: "A", 20)
        XCTAssertEqual([line(chosen), line(all)], [["moved old ->A"], ["moved old ->A"]])
        deliverAll(100)
        sync(110, ["old": "c", "stays": "c"])
        XCTAssertEqual(line(chosen), ["updated old A"])
        deliverAll(200)
        sync(210, deleted: ["old", "stays"])
        XCTAssertEqual([line(chosen), line(all)], [["deleted old A"], ["deleted old A"]])
        XCTAssertEqual(state.endpoints.map(\.olderMeetings), [nil, nil])
        deliverAll(300)
        move("in", to: nil, 310)
        XCTAssertEqual(line(chosen), ["moved in A>-"])
    }

    /// As with a meeting of before the webhooks, of which only index.json tells.
    func testAnOldMeetingThatWasNeverSeenIsToldOnceItIsMoved() {
        register(["A"])
        there["m1"] = at(-1000)
        move("m1", to: "A", 10)
        XCTAssertEqual(line(), ["moved m1 ->A"])
        deliverAll(100)
        sync(110, ["m1": "b"])
        XCTAssertEqual(line(), ["updated m1 A"], "it is not new")
    }

    func testChoosingAFolderOrTheEventDoesNotTellWhatIsInItAlready() {
        register(nil, [.uploaded])
        there["m1"] = at(-100)
        change(10) { $0.move("m1", to: "A") }
        state.endpoints[0].listen(to: [.uploaded, .moved], in: ["A"], now: at(20))
        sync(30)
        XCTAssertEqual(line(), [])
        state.endpoints[0].turn(on: false, now: at(40))
        change(50) { $0.move("m1", to: "B") }
        state.endpoints[0].turn(on: true, now: at(60))
        sync(70)
        XCTAssertEqual(line(), [])
        move("m1", to: "A", 80)
        XCTAssertEqual(line(), ["moved m1 B>A"])
    }

    func testAMeetingMovedOnAnotherMacIsNotToldHere() {
        let (chosen, all) = (register(["A"]), register(nil))
        sync(10, ["m1": "a"])
        deliverAll(11)
        folders.move("m1", to: "A")
        sync(20)
        XCTAssertEqual([line(chosen), line(all)], [[], []])
        sync(30, ["m1": "b"])
        XCTAssertEqual(line(chosen), ["updated m1 A"], "but it is known where it is")
        deliverAll(100)
        // Another Mac takes out what this one put in, before anybody heard.
        move("m1", to: nil, 110)
        deliverAll(200)
        move("m1", to: "A", 210)
        folders.move("m1", to: "B")
        sync(220)
        XCTAssertEqual([line(chosen), line(all)], [[], ["moved m1 ->B"]])
    }

    func testAMoveDuringASyncIsToldByTheNextOne() {
        register(["A"], [.moved])
        sync(10, ["m1": "a"])
        let before = [R2MeetingSummary(id: "m1", state: "done", startedAt: at(9), endedAt: at(9), folderId: nil, pass: "final")]
        change(20) { $0.move("m1", to: "A") }
        state.published(.init(), in: .init(meetings: before, hasAllMoves: false), now: at(21))
        XCTAssertEqual(line(), [])
        sync(30)
        XCTAssertEqual(line(), ["moved m1 ->A"])
    }

    func testAMoveIsToldOnceAlsoWhenTheBucketHasItBeforeTheRest() {
        register(nil, [.moved, .uploaded])
        change(5) { $0.move("m1", to: "A") }
        sync(10, ["m1": "a"], hasAllMoves: false)
        sync(11)
        XCTAssertEqual(line(), ["uploaded m1 A"])
        move("m1", to: "B", 20)
        // The publication is told again after a quit.
        sync(21, ["m1": "a"])
        XCTAssertEqual(line(), ["uploaded m1 B", "moved m1 A>B"])
        XCTAssertNil(state.moving)
    }

    func testTheFileKeepsTheFoldersAndAnOlderVersionDoesNotReadIt() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-webhook-folders-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        register(["A"])
        there["m1"] = at(-100)
        move("m1", to: "A", 10)
        state.began(state.deliveries[0].id)
        change(20) { $0.move("m1", to: "B") }
        let store = WebhookStore(directory: directory)
        store.save(state)
        XCTAssertEqual(store.load(), state)
        XCTAssertEqual(store.load().endpoints[0].olderMeetings, ["m1"])
        // Version 1 would send all meetings to this receiver.
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: directory.appendingPathComponent(WebhookStore.fileName))) as? [String: Any]
        XCTAssertEqual(json?["version"] as? Int, 2)
    }
}
