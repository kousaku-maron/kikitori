import KikitoriR2
import SpeakerCues
import XCTest
@testable import MeetingCore
@testable import MeetingFakes

/// Several Macs with one bucket, one situation at a time (docs/r2-sync.md).
@MainActor
final class MeetingSyncTests: XCTestCase {
    private var root: URL!
    private var bucket: FakeBucket!
    private var time = Date(timeIntervalSince1970: 1_798_000_000)

    override func setUp() async throws {
        continueAfterFailure = false
        root = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-meeting-sync-\(UUID().uuidString)")
        bucket = FakeBucket()
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    /// A Mac, or the same one after a restart when `name` was there before.
    private func mac(_ name: String, bucket other: String = "test", pass: @escaping @MainActor @Sendable (FakeRemote.Moment) async throws -> Void = { _ in }) throws -> FakeMac {
        try FakeMac(name, in: root.appendingPathComponent(name), remote: FakeRemote(bucket: bucket, pass: pass), bucketName: other, now: { [unowned self] in time })
    }

    private func sync(_ macs: FakeMac...) async throws { for mac in macs { try await mac.run() } }

    private func assertSame(_ macs: FakeMac..., file: StaticString = #filePath, line: UInt = #line) {
        for mac in macs {
            XCTAssertEqual(mac.ids, macs[0].ids, file: file, line: line)
            for id in mac.ids { XCTAssertEqual(mac.files(id), bucket.files(of: id), "\(id) on \(mac.identity.code)", file: file, line: line) }
            XCTAssertEqual(mac.folders, macs[0].folders, file: file, line: line)
        }
        XCTAssertEqual(Set(bucket.index?.meetings.map(\.id) ?? []), Set(macs[0].ids), file: file, line: line)
        for meeting in bucket.index?.meetings ?? [] {
            XCTAssertEqual(meeting.etags, bucket.files(of: meeting.id).mapValues(\.md5), file: file, line: line)
        }
        XCTAssertFalse(bucket.everWritten.contains { $0.hasSuffix(".caf") || $0.contains("mic-state") }, file: file, line: line)
    }

    // MARK: - Reading

    func testEveryMacShowsTheMeetingsOfAllWithoutTheirAudio() async throws {
        let (a, b) = (try mac("aaaa"), try mac("bbbb"))
        let one = try a.record(people: ["Ana"], silent: ["Ben"], title: "One")
        let two = try b.record(people: ["Cy"])
        XCTAssertNotEqual(one, two, "started in the same second")
        try await sync(a, b, a)
        assertSame(a, b)
        XCTAssertEqual(b.title(one), "One")
        XCTAssertTrue(a.hasAudio(one))
        XCTAssertFalse(b.hasAudio(one))
        XCTAssertEqual(b.sync.recorder(of: b.record(one)!), .other(name: "Mac aaaa", isCopy: true))
        XCTAssertEqual(a.sync.recorder(of: a.record(one)!), .thisMac)
        XCTAssertEqual(b.changes.last, [one])
    }

    /// 「接続を検証して保存」 writes there, and what it could not delete stays.
    func testWhatACheckOfAKeyLeftBehindIsNoMeeting() async throws {
        let left = "\(R2Layout.checkPrefix)0b8f6a52-6c1e-4b0e-9a55-0d6f2f1f7c11.txt"
        let etag = try bucket.put(Data("kikitori\n".utf8), at: left, condition: .isAbsent)
        let (a, b) = (try mac("aaaa"), try mac("bbbb"))
        let id = try a.record(people: ["Ana"], title: "One")
        try await sync(a, b)
        // The list is made again from what is in the bucket.
        bucket.delete(R2Layout.indexKey)
        try await a.run(isFull: true)
        try await b.run(isFull: true)
        assertSame(a, b)
        XCTAssertEqual(a.ids, [id])
        XCTAssertEqual(bucket.objects[left]?.etag, etag)
    }

    func testNothingNewCostsOneRequest() async throws {
        let (a, b) = (try mac("aaaa"), try mac("bbbb"))
        try a.record(people: ["Ana"])
        try await sync(a, b, a, b)
        bucket.forgetCalls()
        try await sync(a, b)
        XCTAssertEqual(bucket.calls, ["GET": 2])
    }

    func testAMeetingAppearsOnlyWhenAllOfItIsThere() async throws {
        var stop = true
        let a = try mac("aaaa") { moment in
            if case .after(_, let key) = moment, key.hasSuffix("speakers.jsonl"), stop { throw R2Error.network("offline") }
        }
        let b = try mac("bbbb")
        let id = try a.record(people: ["Ana"])
        do { try await a.run(); XCTFail() } catch {}
        XCTAssertFalse(bucket.files(of: id).isEmpty)
        try await b.run(isFull: true)
        XCTAssertEqual(b.ids, [])
        stop = false
        try await sync(a, b)
        assertSame(a, b)
    }

    func testAChangeAppearsOnlyWhenAllOfItIsThere() async throws {
        var stops = false
        let a = try mac("aaaa") { moment in
            if case .after(_, let key) = moment, key.hasSuffix("transcript.json"), stops { throw R2Error.network("offline") }
        }
        let (b, c) = (try mac("bbbb"), try mac("cccc"))
        try await sync(c)
        let id = try a.record(people: ["Ana"])
        try await sync(a, b)
        try a.rename("Ana", to: "Ada", in: id)
        stops = true
        do { try await a.run(); XCTFail() } catch {}
        try await b.run(isFull: true)
        XCTAssertEqual(b.people(id), ["Ana"], "half of the change is in the bucket")
        // It has not seen the meeting before, and knows the files from index.json alone.
        try await sync(c)
        XCTAssertEqual(c.ids, [])
        stops = false
        try await sync(a, b, c)
        XCTAssertEqual(b.people(id), ["Ada"])
        assertSame(a, b)
        assertSame(a, c)
    }

    func testAnotherMacFinishesWhatItsWriterNeverDoes() async throws {
        var stops = false
        let a = try mac("aaaa") { moment in
            if case .after(_, let key) = moment, key.hasSuffix("meeting.json"), stops { throw R2Error.network("offline") }
        }
        let b = try mac("bbbb")
        let id = try a.record(people: ["Ana"])
        try await sync(a, b)
        try a.setTitle("Late", of: id)
        stops = true
        do { try await a.run(); XCTFail() } catch {}
        try await b.run(isFull: true)
        XCTAssertNil(b.title(id))
        time += MeetingSync.patience + 1
        try await b.run()
        XCTAssertEqual(b.title(id), "Late")
        let c = try mac("cccc")
        try await c.run()
        assertSame(b, c)
    }

    // MARK: - Changes on several Macs

    func testChangesOfDifferentThingsAllStay() async throws {
        let (a, b, c) = (try mac("aaaa"), try mac("bbbb"), try mac("cccc"))
        let id = try a.record(people: ["Ana", "Ben"], silent: ["Cy"])
        try await sync(a, b, c)
        try a.setTitle("From A", of: id)
        try b.rename("Ana", to: "Ada", in: id)
        try c.rename("Cy", to: "Cleo", in: id)
        try c.rename("Ben", to: nil, in: id)
        try await sync(a, b, c, a, b)
        XCTAssertEqual(a.title(id), "From A")
        XCTAssertEqual(Set(a.transcript(id)!.segments.map(\.name)), ["Ada", nil])
        XCTAssertEqual(MeetingStore.readParticipants(in: a.folder(id)), ["Cleo", "Ada", "Ben"], "a line that was not Ben's does not mean that Ben was not there")
        assertSame(a, b, c)
        try await sync(a, b, c)
        bucket.forgetCalls()
        try await sync(a, b, c)
        XCTAssertEqual(bucket.writes, [], "at rest")
    }

    /// The other Mac writes after this one has read, and just before it writes.
    func testTwoMacsThatWriteAtTheSameMomentLoseNothing() async throws {
        for shared in ["meetings/", "folders.json", "index.json"] {
            bucket = FakeBucket()
            var (id, meanwhile): (String, (() async throws -> Void)?) = ("", nil)
            let a = try mac("a\(shared.first!)aa") { moment in
                guard case .before(true, let key) = moment, key.hasPrefix(shared == "meetings/" ? R2Layout.meetingPrefix(id: id) : shared), let act = meanwhile else { return }
                meanwhile = nil
                try await act()
            }
            let b = try mac("b\(shared.first!)bb")
            id = try a.record(people: ["Ana", "Ben"])
            try await sync(a, b)
            try a.rename("Ana", to: "Annie", in: id)
            try a.changeFolders { $0.create(named: "A", id: "A") }
            try b.rename("Ben", to: "Benny", in: id)
            try b.changeFolders { $0.create(named: "B", id: "B") }
            meanwhile = { try await b.run() }
            try await a.run()
            XCTAssertNil(meanwhile)
            try await sync(b, a, b)
            assertSame(a, b)
            XCTAssertEqual(a.people(id), ["Annie", "Benny"], shared)
            XCTAssertEqual(Set(a.folders.folders.map(\.name)), ["A", "B"], shared)
            XCTAssertEqual(bucket.index?.meetings.map(\.id), [id], shared)
        }
    }

    func testAChangeTakenBackStaysSoAlsoWhenTheAnswerToItsWriteGotLost() async throws {
        var isLost = false
        let (a, b) = (try mac("aaaa") { moment in
            if case .after(true, let key) = moment, isLost, key.hasSuffix("participants.json") { throw R2Error.network("offline") }
        }, try mac("bbbb"))
        let id = try a.record(people: ["Ana"], silent: ["Ben"], title: "One")
        try await sync(a, b)
        try a.setTitle("Two", of: id)
        try a.rename("Ana", to: "Annie", in: id)
        isLost = true
        try? await a.run()
        XCTAssertTrue(String(decoding: bucket.files(of: id)["meeting.json"]!, as: UTF8.self).contains("Two"), "the bucket has it, and this Mac does not know")
        isLost = false
        try a.setTitle("One", of: id)
        try a.rename("Annie", to: "Ana", in: id)
        try await sync(a, b)
        XCTAssertEqual(a.title(id), "One")
        XCTAssertEqual(a.people(id), ["Ana", "Ben"])
        assertSame(a, b)
    }

    func testOfTwoChangesOfOneThingTheLaterToArriveStays() async throws {
        let (a, b) = (try mac("aaaa"), try mac("bbbb"))
        let id = try a.record(people: ["Ana"], title: "Old")
        try await sync(a, b)
        try b.setTitle("B", of: id)
        try b.rename("Ana", to: "Bea", in: id)
        try a.setTitle("A", of: id)
        try a.rename("Ana", to: "Ada", in: id)
        try await sync(a, b, a)
        XCTAssertEqual(a.title(id), "B")
        XCTAssertEqual(a.people(id), ["Bea"])
        assertSame(a, b)
    }

    func testANewTranscriptTakesOverTheNamesGivenMeanwhile() async throws {
        let (a, b) = (try mac("aaaa"), try mac("bbbb"))
        let id = try a.record(people: ["Ana", "Ben"])
        try await sync(a, b)
        try a.startPass(id)
        try b.setTitle("Named", of: id)
        try b.rename("Ana", to: "Ada", in: id)
        try await sync(b, a)
        XCTAssertEqual(a.record(id)?.state, .transcribing, "nothing changes under the pass")
        try a.endPass(id, take: 1)
        try await sync(a, b)
        XCTAssertEqual(a.title(id), "Named")
        XCTAssertEqual(a.people(id), ["Ada", "Ben"])
        XCTAssertEqual(a.transcript(id)?.segments.first?.text, "take 1")
        assertSame(a, b)
    }

    func testTheLaterNameStaysOverANewTranscriptWithAnotherName() async throws {
        let (a, b) = (try mac("aaaa"), try mac("bbbb"))
        let id = try a.record(people: ["Ana", "Ben"], silent: ["Cy"])
        try await sync(a, b)
        try a.startPass(id)
        try a.endPass(id, take: 1)
        try a.rename("Ana", to: "Anna", in: id)
        try b.rename("Ana", to: "Annie", in: id)
        try await sync(a, b, a)
        assertSame(a, b)
        XCTAssertEqual(a.people(id), ["Annie", "Ben", "Cy"])
        XCTAssertEqual(a.transcript(id)?.segments.count, 4, "the new text stays")
        XCTAssertEqual(a.transcript(id)?.speakerNames, ["Annie", "Ben"])
    }

    func testAQuitAtAnyPointOfTheFirstSyncLeavesWhatANameNeeds() async throws {
        defer { MeetingStore.beforeWrite = nil }
        for stop in 0... {
            bucket = FakeBucket()
            let a = try mac("a\(stop)aa")
            let id = try a.record(people: ["Ana"], silent: ["Ben"])
            try await sync(a)
            let (b, left) = (try mac("b\(stop)bb"), root.appendingPathComponent("quit\(stop)"))
            var writes = 0
            MeetingStore.beforeWrite = {
                if writes == stop { try! FileManager.default.copyItem(at: b.directory, to: left) }
                writes += 1
            }
            try await sync(b)
            MeetingStore.beforeWrite = nil
            guard writes > stop else { return XCTAssertGreaterThan(stop, 4) }

            try a.startPass(id)
            try a.endPass(id, take: 1)
            try await sync(a)
            var isOnline = false
            let again = try FakeMac("b\(stop)bb", in: left, remote: FakeRemote(bucket: bucket) { _ in if !isOnline { throw R2Error.network("offline") } }, now: { [unowned self] in time })
            try? await again.run()
            if again.record(id) != nil { try again.rename("Ana", to: "Annie", in: id) }
            isOnline = true
            let isNamed = again.record(id) != nil
            try await sync(again, a, again)
            assertSame(a, again)
            XCTAssertEqual(a.transcript(id)?.segments.count, 2, "the new text stays, after \(stop) writes")
            XCTAssertEqual(a.people(id), [isNamed ? "Annie" : "Ana", "Ben"])
        }
    }

    func testFoldersOfAllMacsStay() async throws {
        let (a, b) = (try mac("aaaa"), try mac("bbbb"))
        let (one, two) = (try a.record(people: ["Ana"]), try b.record(people: ["Ben"]))
        try a.changeFolders { $0.move(one, to: $0.create(named: "Work", id: "W")) }
        try b.changeFolders { $0.move(two, to: $0.create(named: "Home", id: "H")) }
        try await sync(a, b, a)
        XCTAssertEqual(a.folders.folders.map(\.id), ["W", "H"])
        XCTAssertEqual(a.folders.meetings, [one: "W", two: "H"])
        assertSame(a, b)
        // One deletes a folder while the other renames it and puts a meeting into it.
        try a.changeFolders { $0.delete("H") }
        try b.changeFolders {
            $0.rename("H", to: "House")
            $0.move(one, to: "H")
        }
        try await sync(a, b, a)
        XCTAssertEqual(a.folders.folders.map(\.id), ["W"])
        XCTAssertEqual(a.folders.meetings, [:])
        assertSame(a, b)
        XCTAssertEqual(bucket.index?.folders.map(\.name), ["Work"])
    }

    // MARK: - Deletions

    func testADeletionReachesAllMacsAndTheAudioAndStays() async throws {
        let (a, b, c) = (try mac("aaaa"), try mac("bbbb"), try mac("cccc"))
        let id = try a.record(people: ["Ana"])
        try await sync(a, b, c)
        try b.delete(id)
        // `c` has been offline with a change, and so has the Mac with the audio.
        try c.setTitle("Late", of: id)
        try a.setTitle("Later", of: id)
        try await sync(b, c, a, b, c)
        XCTAssertEqual([a.ids, b.ids, c.ids], [[], [], []])
        XCTAssertEqual(bucket.keys, ["deleted/\(id).json", "index.json"] + (bucket.folders == nil ? [] : ["folders.json"]))
        XCTAssertEqual(a.webhooks.deliveries.filter { $0.event == .deleted }.count, 0)
        XCTAssertEqual(b.webhooks.deliveries.filter { $0.event == .deleted }.count, 1)
    }

    func testAMeetingDeletedWhileItIsTranscribedGoesWhenThatIsOver() async throws {
        let (a, b) = (try mac("aaaa"), try mac("bbbb"))
        let id = try a.record(people: ["Ana"])
        try await sync(a, b)
        try a.startPass(id)
        try b.delete(id)
        try await sync(b, a)
        XCTAssertEqual(a.ids, [id])
        try a.endPass(id, take: 1)
        try await sync(a, b)
        XCTAssertEqual([a.ids, b.ids], [[], []])
        XCTAssertTrue(bucket.files(of: id).isEmpty)
    }

    func testADeletionCutOffAtAnyPointEndsAtTheNextSync() async throws {
        for stop in 0..<9 {
            bucket = FakeBucket()
            var left = Int.max
            let directory = "bbbb\(stop)"
            func deleting() throws -> FakeMac {
                try FakeMac("bbbb", in: root.appendingPathComponent(directory), remote: FakeRemote(bucket: bucket) { _ in
                    left -= 1
                    if left < 0 { throw R2Error.network("offline") }
                }, now: { [unowned self] in time })
            }
            let (a, b) = (try FakeMac("aaaa", in: root.appendingPathComponent("a\(stop)"), remote: FakeRemote(bucket: bucket), now: { [unowned self] in time }), try deleting())
            let id = try a.record(people: ["Ana"])
            try await sync(a, b)
            try b.delete(id)
            left = stop * 2
            try? await b.run()
            try await a.run(isFull: true)
            left = .max
            let again = try deleting()
            try await sync(again, a, again)
            XCTAssertEqual([a.ids, again.ids], [[], []], "stopped after \(stop)")
            XCTAssertTrue(bucket.files(of: id).isEmpty)
            XCTAssertEqual(bucket.index?.meetings.count, 0)
        }
    }

    func testAMeetingDeletedDuringASyncDoesNotComeBackWithIt() async throws {
        let a = try mac("aaaa")
        let ids = [try a.record(people: ["Ana"]), try a.record(people: ["Ben"])].sorted()
        var during: (() throws -> Void)?
        let b = try mac("bbbb") { moment in
            guard case .before(_, let key) = moment, let act = during, key.hasPrefix("meetings/") else { return }
            during = nil
            try act()
        }
        try await sync(a, b)
        for id in ids { try a.setTitle("New", of: id) }
        try await sync(a)
        bucket.forgetCalls()
        // The newest comes first, and the user deletes the other one meanwhile.
        during = { try b.delete(ids[0]) }
        try await b.run()
        XCTAssertNil(during)
        XCTAssertEqual(b.ids, [ids[1]])
        XCTAssertFalse(b.changes.last!.contains(ids[0]), "not even for a moment")
        try await sync(b, a)
        assertSame(a, b)
        XCTAssertEqual(a.ids, [ids[1]])
    }

    func testNobodyIsToldOfAMeetingThatNeverLeftTheMac() async throws {
        let a = try mac("aaaa")
        let id = try a.record(people: ["Ana"])
        try a.delete(id)
        try await sync(a)
        XCTAssertEqual(a.webhooks.deliveries.map(\.event), [])
    }

    // MARK: - Nothing here goes without a mark

    func testNothingInTheBucketButAMarkDeletesAMeeting() async throws {
        let (a, b) = (try mac("aaaa"), try mac("bbbb"))
        let ids = [try a.record(people: ["Ana"]), try b.record(people: ["Ben"])].sorted()
        try await sync(a, b, a)
        func assertAllStay(_ what: String) async throws {
            try? await a.run(isFull: true)
            try? await b.run(isFull: true)
            XCTAssertEqual([a.ids, b.ids], [ids, ids], what)
        }
        for text in ["", "{", "[]", #"{"version":1}"#, #"{"version":2,"meetings":[]}"#, #"{"version":1,"updatedAt":"2026-12-23T06:00:00Z","folders":[],"meetings":[]}"#] {
            _ = try bucket.put(Data(text.utf8), at: "index.json", condition: nil)
            try await assertAllStay("index.json is \(text)")
        }
        bucket.delete("index.json")
        try await assertAllStay("no index.json")
        for key in bucket.keys { bucket.delete(key) }
        try await assertAllStay("an empty bucket")
        XCTAssertEqual(bucket.index?.meetings.count, 2, "each Mac sent its own again, and what it has of the other's came back with it")
        assertSame(a, b)
        _ = try bucket.put(Data("no mark".utf8), at: "deleted/\(ids[0]).json", condition: nil)
        try await assertAllStay("a mark that is none")
    }

    func testAnotherBucketGetsTheMeetingsOfThisMacAndTakesNoneAway() async throws {
        let (a, b) = (try mac("aaaa"), try mac("bbbb"))
        let (one, two) = (try a.record(people: ["Ana"]), try b.record(people: ["Ben"]))
        try await sync(a, b, a)
        bucket = FakeBucket()
        let moved = try mac("aaaa", bucket: "other")
        try await sync(moved)
        XCTAssertEqual(moved.ids, [one, two].sorted())
        XCTAssertEqual(bucket.index?.meetings.map(\.id), [one], "a copy of another Mac's meeting stays here only")
    }

    func testAKeyThatMayOnlyReadStillShowsTheMeetings() async throws {
        let a = try mac("aaaa")
        let id = try a.record(people: ["Ana"])
        try await sync(a)
        let b = try FakeMac("bbbb", in: root.appendingPathComponent("bbbb"), remote: ReadOnly(bucket: bucket), now: { [unowned self] in time })
        let own = try b.record(people: ["Ben"])
        do { try await b.run(); XCTFail() } catch {}
        XCTAssertEqual(b.ids, [id, own].sorted())
    }

    private struct ReadOnly: R2RemoteStorage {
        let bucket: FakeBucket
        func verifyConnection(config: R2ConnectionConfig) async throws {}
        func putObject(config: R2ConnectionConfig, key: String, data: Data, contentType: String, condition: R2WriteCondition) async throws -> String {
            throw R2Error.s3Unauthorized(status: 403, bucket: "b")
        }
        func getObject(config: R2ConnectionConfig, key: String, unlessETag: String?, largest: Int) async throws -> R2Reading { try await bucket.get(key, unless: unlessETag, largest: largest) }
        func deleteObject(config: R2ConnectionConfig, key: String) async throws { throw R2Error.s3Unauthorized(status: 403, bucket: "b") }
        func listAllObjects(config: R2ConnectionConfig, prefix: String?) async throws -> [R2ObjectSummary] { await bucket.list(prefix) }
    }

    // MARK: - What the bucket says is not trusted

    func testWhatCannotBeAMeetingIsSkipped() async throws {
        let (a, b) = (try mac("aaaa"), try mac("bbbb"))
        let good = try a.record(people: ["Ana"])
        try await sync(a, b)
        let kept = b.files(good)
        func line(_ id: String) -> R2MeetingSummary {
            R2MeetingSummary(id: id, state: "done", startedAt: time, etags: bucket.files(of: id).mapValues(\.md5))
        }
        func meeting(_ id: String, version: Int = 1, state: String = "done") -> Data {
            Data(#"{"version":\#(version),"id":"\#(id)","state":"\#(state)","startedAt":"2026-12-23T06:00:00Z","sampleRate":48000,"devices":{"mic":"","system":""}}"#.utf8)
        }
        var index = bucket.index!
        for (id, data) in [("20261223-150000-zzzz", meeting("another")), ("20261223-150001-zzzz", meeting("20261223-150001-zzzz", version: 2)),
                           ("20261223-150002-zzzz", Data("{".utf8)), ("20261223-150003-zzzz", meeting("20261223-150003-zzzz", state: "recording")),
                           ("20261223-150004-zzzz", Data(count: R2Layout.largestFile + 1))] {
            _ = try bucket.put(data, at: "meetings/\(id)/meeting.json", condition: nil)
            index.meetings.append(line(id))
        }
        for id in ["..", "../../x", "/etc", ".hidden", ""] {
            _ = try bucket.put(meeting(id), at: "meetings/\(id)/meeting.json", condition: nil)
            index.meetings.append(R2MeetingSummary(id: id, state: "done", startedAt: time, etags: ["meeting.json": meeting(id).md5, "../../../x": "e"]))
        }
        // One that is here gets a file that nobody can read.
        _ = try bucket.put(Data("{".utf8), at: "meetings/\(good)/transcript.json", condition: nil)
        index.meetings.removeAll { $0.id == good }
        index.meetings.append(line(good))
        _ = try bucket.put(try R2JSON.makeEncoder().encode(index), at: "index.json", condition: nil)
        for _ in 0..<2 { try await b.run(isFull: true) }
        XCTAssertEqual(b.ids, [good])
        XCTAssertEqual(b.files(good), kept)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted(), ["aaaa", "bbbb"])
        bucket.forgetCalls()
        try await b.run()
        XCTAssertLessThan(bucket.calls["GET"] ?? 0, 4, "not read again and again")
    }

    func testWhatALaterVersionAddsStays() async throws {
        let (a, b) = (try mac("aaaa"), try mac("bbbb"))
        let id = try a.record(people: ["Ana"])
        try a.changeFolders { $0.create(named: "Work", id: "W") }
        try await sync(a, b)
        func add(_ key: String, _ change: (inout JSONValue) -> Void) throws -> String {
            var json = JSONValue.parse(bucket[key]!)!
            change(&json)
            return try bucket.put(try MeetingStore.encoded(json), at: key, condition: nil)
        }
        var etags = bucket.index!.meetings[0].etags!
        etags["meeting.json"] = try add("meetings/\(id)/meeting.json") { $0["later"] = .string("kept") }
        etags["transcript.json"] = try add("meetings/\(id)/transcript.json") { json in
            json["segments"] = .array(json["segments"]!.array!.map { var line = $0; line["later"] = .integer(1); return line })
        }
        _ = try add("folders.json") { $0["later"] = .bool(true) }
        _ = try add("index.json") { json in
            json["later"] = .string("kept")
            json["meetings"] = .array(json["meetings"]!.array!.map { var line = $0; line["etags"] = .object(etags.mapValues(JSONValue.string)); line["later"] = .null; return line })
        }
        try await sync(b)
        try b.setTitle("Title", of: id)
        try b.rename("Ana", to: "Ada", in: id)
        try b.changeFolders { $0.rename("W", to: "Job") }
        try await sync(b, a)
        assertSame(a, b)
        XCTAssertEqual(JSONValue.parse(bucket["meetings/\(id)/meeting.json"]!)?["later"], .string("kept"))
        XCTAssertEqual(JSONValue.parse(bucket["meetings/\(id)/transcript.json"]!)?["segments"]?.array?.first?["later"], .integer(1))
        XCTAssertEqual(JSONValue.parse(bucket["folders.json"]!)?["later"], .bool(true))
        XCTAssertEqual(JSONValue.parse(bucket["index.json"]!)?["later"], .string("kept"))
        XCTAssertEqual(JSONValue.parse(bucket["index.json"]!)?["meetings"]?.array?.first?["later"], .null)
    }

    // MARK: - With version 0.10

    private func old(_ name: String) throws -> (mac: FakeMac, old: OldMac) {
        let mac = try mac(name)
        return (mac, OldMac(directory: mac.directory))
    }

    func testTheFirstSyncOfThisVersionSendsNoFileAgain() async throws {
        var (a, old) = try old("aaaa")
        let ids = [try a.record(people: ["Ana"], isOld: true), try a.record(people: ["Ben"], silent: ["Cy"], isOld: true)]
        old.pending = Set(ids)
        try await old.upload(to: bucket) {}
        // As version 0.10 leaves it.
        try Data(#"{"version":1,"pendingUpserts":[],"pendingDeletes":[],"foldersDirty":false,"indexDirty":false}"#.utf8).write(to: R2SyncQueueStore(directory: a.directory).file)
        let new = try mac("aaaa")
        bucket.forgetCalls()
        try await sync(new)
        XCTAssertEqual(bucket.writes, ["index.json"])
        XCTAssertEqual(bucket.index?.meetings.map(\.recordedBy), [new.identity.id, new.identity.id])
        let b = try mac("bbbb")
        try await sync(b)
        assertSame(new, b)
        XCTAssertEqual(new.webhooks.deliveries, [], "nothing new happened")
    }

    func testAnOldVersionThatOverwritesTheListTakesNothingAway() async throws {
        let (a, b) = (try mac("aaaa"), try mac("bbbb"))
        let id = try a.record(people: ["Ana"], title: "New")
        try a.changeFolders { $0.move(id, to: $0.create(named: "Work", id: "W")) }
        try await sync(a, b)
        var (c, old) = try old("cccc")
        let other = try c.record(people: ["Cy"], isOld: true)
        try c.changeFolders { $0.move(other, to: $0.create(named: "Old", id: "O")) }
        old.pending = [other]
        try await old.upload(to: bucket) {}
        XCTAssertEqual(bucket.index?.meetings.map(\.id), [other])
        try await sync(b, a, b)
        assertSame(a, b)
        XCTAssertEqual(a.ids, [id, other].sorted())
        XCTAssertEqual(Set(a.folders.folders.map(\.id)), ["W", "O"])
        XCTAssertEqual(a.folders.meetings, [id: "W", other: "O"])
        XCTAssertEqual(b.sync.recorder(of: b.record(other)!), .other(name: nil, isCopy: true))
    }

    func testAnOldVersionCannotBringADeletedMeetingBack() async throws {
        var (c, old) = try old("cccc")
        let id = try c.record(people: ["Cy"], isOld: true)
        old.pending = [id]
        try await old.upload(to: bucket) {}
        let (a, b) = (try mac("aaaa"), try mac("bbbb"))
        try await sync(a, b)
        try b.delete(id)
        try await sync(b)
        try await old.upload(to: bucket) {}
        XCTAssertFalse(bucket.files(of: id).isEmpty)
        try await sync(a, b)
        XCTAssertEqual([a.ids, b.ids], [[], []])
        XCTAssertTrue(bucket.files(of: id).isEmpty)
        XCTAssertEqual(bucket.index?.meetings.count, 0)
        // And it goes there too, once that Mac has this version.
        let new = try mac("cccc")
        try await sync(new)
        XCTAssertEqual(new.ids, [])
    }

    func testTwoRecordingsWithOneOldIDBothStay() async throws {
        var (a, oldA) = try old("aaaa"), (b, oldB) = try old("bbbb")
        let id = try a.record(people: ["Ana"], isOld: true, lasting: 60)
        XCTAssertEqual(try b.record(people: ["Ben"], isOld: true, lasting: 90), id)
        try b.changeFolders { $0.move(id, to: $0.create(named: "Work", id: "W")) }
        oldB.pending = [id]
        oldA.pending = [id]
        try await oldB.upload(to: bucket) {}
        try await oldA.upload(to: bucket) {}
        a = try mac("aaaa")
        b = try mac("bbbb")
        try await sync(a, b, a)
        assertSame(a, b)
        XCTAssertEqual(a.ids, [id, "\(id)-bbbb"])
        XCTAssertEqual(a.people(id), ["Ana"])
        XCTAssertEqual(a.people("\(id)-bbbb"), ["Ben"])
        XCTAssertTrue(b.hasAudio("\(id)-bbbb"))
        XCTAssertFalse(b.hasAudio(id))
        XCTAssertEqual(b.folders.meetings, ["\(id)-bbbb": "W"])
    }

    func testAMacFilledFromAnotherTakesNothingOver() async throws {
        let a = try mac("aaaa")
        let ids = [try a.record(people: ["Ana"], isOld: true), try a.record(people: ["Ben"])]
        try await sync(a)
        try FileManager.default.copyItem(at: a.directory, to: root.appendingPathComponent("bbbb"))
        let b = try mac("bbbb")
        try b.setTitle("From B", of: ids[0])
        try await sync(b, a)
        assertSame(a, b)
        XCTAssertEqual(Set(bucket.index!.meetings.map(\.recordedBy)), [a.identity.id])
        XCTAssertEqual(b.sync.recorder(of: b.record(ids[0])!), .other(name: "Mac aaaa", isCopy: false))
        XCTAssertFalse(b.webhooks.deliveries.contains { $0.event == .uploaded && !a.webhooks.deliveries.map(\.id.message).contains($0.id.message) })
    }

    // MARK: - Webhooks

    func testOnlyTheMacThatDidItTells() async throws {
        let (a, b) = (try mac("aaaa"), try mac("bbbb"))
        let id = try a.record(people: ["Ana"])
        try await sync(a, b, a, b)
        XCTAssertEqual(a.webhooks.deliveries.map(\.event), [.uploaded])
        XCTAssertEqual(b.webhooks.deliveries.map(\.event), [])
        try b.setTitle("From B", of: id)
        try await sync(b, a, b)
        XCTAssertEqual(a.webhooks.deliveries.map(\.event), [.uploaded])
        XCTAssertEqual(b.webhooks.deliveries.map(\.event), [.updated])
        try b.delete(id)
        try await sync(b, a, b)
        XCTAssertEqual(a.webhooks.deliveries.map(\.event), [], "nobody is told to read what is gone")
        XCTAssertEqual(b.webhooks.deliveries.map(\.event).filter { $0 == .deleted }.count, 1)
    }

    private func moves(_ mac: FakeMac) -> [String] {
        mac.webhooks.deliveries.filter { $0.event == .moved }.map { "\($0.meetingId) \($0.move?.from ?? "-")>\($0.folder ?? "-")" }.sorted()
    }

    func testAMoveIsToldByItsMacOnceTheBucketHasIt() async throws {
        var isBroken = false
        var seen: [String] = []
        let a = try mac("aaaa") { moment in
            if case .before(true, let key) = moment { seen.append(key) }
            if isBroken, case .before(true, R2Layout.indexKey) = moment { throw R2Error.network("offline") }
        }
        let b = try mac("bbbb")
        let id = try a.record(people: ["Ana"])
        try await sync(a, b)
        try b.changeFolders { $0.create(named: "One", id: "F1") }
        try b.changeFolders { $0.move(id, to: "F1") }
        XCTAssertEqual(moves(b), [], "only on this Mac so far")
        try await sync(b, a, b)
        XCTAssertEqual([moves(a), moves(b)], [[], ["\(id) ->F1"]], "also of a meeting that another Mac recorded")

        // folders.json arrives, and index.json does not.
        try a.changeFolders { $0.create(named: "Two", id: "F2") }
        try a.changeFolders { $0.move(id, to: "F2") }
        isBroken = true
        do { try await a.run(); XCTFail("it is offline") } catch {}
        XCTAssertEqual(seen.last, R2Layout.indexKey)
        XCTAssertEqual(bucket.folders?.folder(of: id)?.id, "F2")
        XCTAssertEqual(moves(a), [])
        let again = try mac("aaaa")
        try await again.run()
        XCTAssertEqual(bucket.index?.meetings.first?.folderId, "F2")
        XCTAssertEqual(moves(again), ["\(id) F1>F2"], "also after a quit")
        try await sync(b)
        XCTAssertEqual(moves(b), ["\(id) ->F2"], "what waits there names the folder of now")

        // Deleted with everything in it.
        again.webhooks.deliveries.forEach { again.webhooks.finish($0.id, .delivered, now: time) }
        try again.changeFolders { $0.delete("F2") }
        try await again.run()
        XCTAssertEqual(moves(again), ["\(id) F2>-"])
        try await again.run(isFull: true)
        XCTAssertEqual(moves(again).count, 1)
    }

    /// The first sync with a bucket is no move of what has long been in its folder.
    func testMeetingsThatWereFiledBeforeTheReceiverCameAreNotTold() async throws {
        let a = try mac("aaaa")
        let old = try a.record(people: ["Ana"])
        time += 100
        try a.changeFolders { $0.create(named: "One", id: "F1") }
        try a.changeFolders { $0.move(old, to: "F1") }
        time += 100
        let endpoint = WebhookEndpoint(id: UUID(), registeredAt: time, events: Set(WebhookEvent.allCases))
        a.webhooks.endpoints = [endpoint]
        time += 100
        let new = try a.record(people: ["Ben"])
        try a.changeFolders { $0.move(new, to: "F1") }
        time += 100
        try await sync(a)
        XCTAssertEqual(a.webhooks.deliveries.map { "\($0.event.rawValue) \($0.meetingId) \($0.folder ?? "-")" }, ["meeting.uploaded \(new) F1"])
    }

    // MARK: - IDs

    func testTheIDTellsMacsApartAndNeverRepeats() throws {
        let macs = ["one", "two"].map { MacIdentity(edition: .development, hardware: $0, user: 501) }
        XCTAssertEqual(macs[0], MacIdentity(edition: .development, hardware: "one", user: 501))
        XCTAssertNotEqual(macs[0].code, macs[1].code)
        XCTAssertNotEqual(macs[0].id, MacIdentity(edition: .development, hardware: "one", user: 502).id)
        let id = MeetingStore.makeID(startedAt: time, on: macs[0])
        XCTAssertTrue(id.hasSuffix("-" + macs[0].code) && R2Layout.isMeetingID(id))
        let folder = root.appendingPathComponent("ids")
        XCTAssertEqual(try MeetingStore.createFolder(id: id, in: folder, avoiding: [id]).id, id + "-2", "its mark would delete the new meeting")
        XCTAssertEqual(try MeetingStore.createFolder(id: id, in: folder, avoiding: [id]).id, id + "-3")
        XCTAssertFalse(MacName.model.contains("("))
        XCTAssertFalse(MacName.model.isEmpty)
    }
}
