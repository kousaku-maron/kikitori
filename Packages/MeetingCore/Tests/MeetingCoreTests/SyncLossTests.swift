import KikitoriR2
import SpeakerCues
import XCTest
@testable import MeetingCore
@testable import MeetingFakes

/// Ways in which people could lose data, or get back what they deleted: a full disk, a broken file, a
/// backup, another bucket, an old version. Each test found a defect once.
@MainActor
final class SyncLossTests: XCTestCase {
    private var root: URL!
    private var bucket: FakeBucket!
    private var time = Date(timeIntervalSince1970: 1_798_000_000)

    override func setUp() async throws {
        continueAfterFailure = false
        root = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-loss-\(UUID().uuidString)")
        bucket = FakeBucket()
    }

    override func tearDown() async throws {
        MeetingStore.beforeWrite = nil
        try? FileManager.default.removeItem(at: root)
    }

    private func mac(_ name: String, in directory: String? = nil, of other: FakeBucket? = nil, named bucketName: String = "test", clock: (() -> Date)? = nil,
                     pass: @escaping @MainActor @Sendable (FakeRemote.Moment) async throws -> Void = { _ in }) throws -> FakeMac {
        try FakeMac(name, in: root.appendingPathComponent(directory ?? name), remote: FakeRemote(bucket: other ?? bucket, pass: pass), bucketName: bucketName,
                    now: clock ?? { [unowned self] in time })
    }

    private func sync(_ macs: FakeMac...) async throws { for mac in macs { try await mac.run() } }

    private func assertSame(_ a: FakeMac, _ b: FakeMac, _ id: String) { XCTAssertEqual(a.files(id), b.files(id)) }

    private func setPermissions(_ mode: Int, _ item: URL) throws { try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: item.path) }

    private func copy(_ from: String, to: String) throws { try FileManager.default.copyItem(at: root.appendingPathComponent(from), to: root.appendingPathComponent(to)) }

    // MARK: - Deletions made while the sync is off

    /// Version 0.10 kept every deletion in r2-sync.json, whether it synced or not.
    func testDeletionsOfVersion010WithoutSyncDoNotGoToTheOtherMacs() async throws {
        // The new Mac was filled from the old one, and has everything, with its audio.
        let b = try mac("bbbb")
        let id = try b.record(people: ["Ana"], isOld: true)
        try await sync(b)
        // On the old Mac, where the sync was never on, the user made room.
        let old = root.appendingPathComponent("aaaa")
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try Data(#"{"version":1,"pendingUpserts":[],"pendingDeletes":["\#(id)"],"foldersDirty":false,"indexDirty":true}"#.utf8)
            .write(to: R2SyncQueueStore(directory: old).file)
        let a = try mac("aaaa")
        try await sync(a, b)
        XCTAssertEqual(b.ids, [id], "the meeting and its only audio are gone from the other Mac")
    }

    /// It promised to delete the files in the bucket, and said nothing of other Macs.
    func testADeletionThatVersion010HadNotSentLeavesTheOtherMacsAlone() async throws {
        let b = try mac("bbbb")
        let (shared, alone) = (try b.record(people: ["Ana"], isOld: true), "20260101-000000")
        try await sync(b)
        for name in ["meeting.json", "transcript.json"] {
            _ = try bucket.put(Data(#"{"version":1}"#.utf8), at: R2Layout.objectKey(meetingId: alone, fileName: name), condition: nil)
        }
        let old = root.appendingPathComponent("aaaa")
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try Data(#"{"version":1,"pendingUpserts":[],"pendingDeletes":["\#(shared)","\#(alone)"],"foldersDirty":false,"indexDirty":true,"lastSyncedAt":"2026-12-20T00:00:00Z"}"#.utf8)
            .write(to: R2SyncQueueStore(directory: old).file)
        let a = try mac("aaaa")
        try await sync(a)
        XCTAssertEqual(bucket.files(of: shared), [:])
        XCTAssertEqual(bucket.index?.meetings.map(\.id), [])
        XCTAssertFalse(a.sync.state.hasPendingWork)
        try await sync(b)
        XCTAssertEqual(b.ids, [shared])
        XCTAssertTrue(b.hasAudio(shared))
        XCTAssertEqual(bucket.index?.meetings.map(\.id), [shared])
        XCTAssertEqual(bucket.files(of: alone), [:])
    }

    // MARK: - Folders

    private func twoMacsWithFolders() async throws -> (FakeMac, FakeMac, String) {
        let (a, b) = (try mac("aaaa"), try mac("bbbb"))
        let id = try a.record(people: ["Ana"])
        try a.changeFolders { $0.move(id, to: $0.create(named: "One", id: "F1")) }
        try a.changeFolders { $0.create(named: "Two", id: "F2") }
        try await sync(a, b)
        XCTAssertEqual(b.folders.folders.map(\.id), ["F1", "F2"])
        return (a, b, id)
    }

    func testABrokenFoldersFileOnOneMacDeletesNoFolders() async throws {
        let (a, b, id) = try await twoMacsWithFolders()
        try Data().write(to: b.folderStore.file)
        let again = try mac("bbbb")
        // Any change of folders, here or there, is enough.
        try a.changeFolders { $0.create(named: "Three", id: "F3") }
        try await sync(a, again, a)
        XCTAssertEqual(a.folders.folders.map(\.id), ["F1", "F2", "F3"])
        XCTAssertEqual(a.folders.meetings, [id: "F1"])
    }

    func testAMissingFoldersFileOnOneMacDeletesNoFolders() async throws {
        let (a, b, id) = try await twoMacsWithFolders()
        try FileManager.default.removeItem(at: b.folderStore.file)
        let again = try mac("bbbb")
        try again.changeFolders { $0.create(named: "Three", id: "F3") }
        try await sync(again, a)
        XCTAssertEqual(a.folders.folders.map(\.id), ["F1", "F2", "F3"])
        XCTAssertEqual(a.folders.meetings, [id: "F1"])
    }

    /// folders.json cannot be written at the moment when it takes over another Mac's folder.
    private func failToSaveFolders(_ mac: FakeMac) async throws {
        let (directory, file) = (mac.directory, R2SyncQueueStore(directory: mac.directory).file)
        MeetingStore.beforeWrite = {
            guard let state = try? String(contentsOf: file, encoding: .utf8), state.contains("foldersToWrite") else { return }
            try? FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)
        }
        do { try await mac.run(); XCTFail("the disk is not full") } catch {
            MeetingStore.beforeWrite = nil
            try setPermissions(0o755, directory)
            mac.sync.failed("\(error)")
        }
    }

    func testAFullDiskWhileFoldersArriveDeletesNoFolders() async throws {
        let (a, b, _) = try await twoMacsWithFolders()
        try a.changeFolders { $0.create(named: "Three", id: "F3") }
        try await sync(a)
        try await failToSaveFolders(b)
        // There is room again.
        try await sync(b)
        try b.changeFolders { $0.create(named: "Four", id: "F4") }
        try await sync(b, a)
        XCTAssertEqual(a.folders.folders.map(\.id), ["F1", "F2", "F3", "F4"])
    }

    func testAFolderMadeAfterAFullDiskIsThereAtTheNextLaunch() async throws {
        let (a, b, _) = try await twoMacsWithFolders()
        try a.changeFolders { $0.create(named: "Three", id: "F3") }
        try await sync(a)
        try await failToSaveFolders(b)
        try b.changeFolders { $0.create(named: "Four", id: "F4") }
        let again = try mac("bbbb")
        XCTAssertTrue(again.folders.folders.contains { $0.id == "F4" }, "\(again.folders.folders.map(\.id))")
    }

    /// The user has confirmed it, and the app quit before the folder was gone.
    func testADeletionCutOffByAQuitIsDoneAtTheNextLaunch() async throws {
        let a = try mac("aaaa")
        let id = try a.record(people: ["Ana"])
        try await sync(a)
        try a.sync.willDelete(id, isOn: true)
        XCTAssertEqual(a.ids, [id])
        XCTAssertEqual(try mac("aaaa").ids, [])
    }

    // MARK: - Several buckets

    func testADeletionNotSentYetSurvivesAVisitToAnotherBucket() async throws {
        let a = try mac("aaaa")
        let id = try a.record(people: ["Ana"])
        try await sync(a)
        try a.delete(id)
        let other = FakeBucket()
        try await sync(try mac("aaaa", of: other, named: "other"))
        let back = try mac("aaaa")
        try await sync(back)
        XCTAssertEqual(back.ids, [], "the deleted meeting is back")
    }

    func testAMeetingDeletedWithAnotherBucketDoesNotComeBack() async throws {
        let a = try mac("aaaa"), b = try mac("bbbb")
        let id = try a.record(people: ["Ana"])
        try await sync(a, b)
        let there = try mac("aaaa", of: FakeBucket(), named: "other")
        try await sync(there)
        try there.delete(id)
        try await sync(there)
        let back = try mac("aaaa")
        try await sync(back, b)
        XCTAssertEqual([back.ids, b.ids], [[], []], "the deleted meeting is back, or still there")
    }

    func testADeletionGoesAlongToANewBucket() async throws {
        let a = try mac("aaaa")
        let id = try a.record(people: ["Ana"])
        try await sync(a)
        try copy("aaaa", to: "bbbb")
        try a.delete(id)
        try await sync(a)
        // The other Mac was off all the time. Both move to another bucket.
        let new = FakeBucket()
        let (a2, b2) = (try mac("aaaa", of: new, named: "new"), try mac("bbbb", of: new, named: "new"))
        try await sync(a2, b2, a2)
        XCTAssertEqual(a2.ids, [], "the deleted meeting is back")
    }

    /// The Mac that comes later to the new bucket has not heard of the last changes in the old one.
    func testAMacThatIsBehindTakesNoTitleOrTextToANewBucket() async throws {
        let (a, b) = (try mac("aaaa"), try mac("bbbb"))
        let (mine, theirs) = (try a.record(people: ["Ana"], title: "One"), try b.record(people: ["Ben"], title: "Two"))
        try await sync(a, b, a)
        try copy("aaaa", to: "cccc")
        try a.setTitle("One again", of: mine)
        try a.startPass(mine)
        try a.endPass(mine, take: 1)
        try await sync(a)
        let new = FakeBucket()
        // `c` was filled from `a`, so what it has is no copy.
        let (a2, c2) = (try mac("aaaa", of: new, named: "new"), try mac("cccc", of: new, named: "new"))
        try await sync(a2, c2, a2)
        XCTAssertEqual([a2.title(mine), c2.title(mine)], ["One again", "One again"])
        XCTAssertEqual(c2.transcript(mine)?.segments.map(\.text), ["take 1", "take 1"])
        XCTAssertEqual(a2.title(theirs), "Two")
    }

    func testComingBackToABucketKeepsTheChangesOfBothSides() async throws {
        let (a, b) = (try mac("aaaa"), try mac("bbbb"))
        let (one, two) = (try a.record(people: ["Ana"], title: "One"), try a.record(people: ["Ben"], id: "20260101-000000-aaaa", title: "Two"))
        try a.changeFolders { $0.create(named: "Gone", id: "F1") }
        try await sync(a, b)
        try copy("bbbb", to: "cccc")
        let there = try mac("aaaa", of: FakeBucket(), named: "other")
        try await sync(there)
        try there.setTitle("One, from here", of: one)
        try there.changeFolders { $0.delete("F1") }
        try await sync(there)
        try b.setTitle("Two, from there", of: two)
        try await sync(b)
        let back = try mac("aaaa")
        try await sync(back, b)
        for mac in [back, b] {
            XCTAssertEqual([mac.title(one), mac.title(two)], ["One, from here", "Two, from there"])
            XCTAssertEqual(mac.folders.folders, [])
        }
    }

    /// A name given in one bucket, a title in the other, for one meeting.
    func testComingBackToABucketKeepsBothChangesOfOneMeeting() async throws {
        let (a, b) = (try mac("aaaa"), try mac("bbbb"))
        let id = try a.record(people: ["Ana", "Ben"], title: "One")
        try await sync(a, b)
        let there = try mac("aaaa", of: FakeBucket(), named: "other")
        try await sync(there)
        try there.rename("Ana", to: "Annie", in: id)
        try there.rename("Ben", to: nil, in: id)
        try await sync(there)
        let back = try mac("aaaa")
        try await sync(back, b)
        XCTAssertEqual([back.people(id), b.people(id)], [["Annie", "Ben"], ["Annie", "Ben"]])
        XCTAssertEqual(back.transcript(id)?.segments.compactMap(\.name), ["Annie"], "Ben was there, and speaks under no name")
        assertSame(back, b, id)
    }

    // MARK: - A broken r2-sync.json

    func testANewTextSurvivesTheLossOfAllThatTheSyncKeeps() async throws {
        let a = try mac("aaaa")
        let id = try a.record(people: ["Ana"], title: "One")
        try await sync(a)
        try a.startPass(id)
        try a.endPass(id, take: 1)
        try Data().write(to: R2SyncQueueStore(directory: a.directory).file)
        try FileManager.default.removeItem(at: a.directory.appendingPathComponent(SyncedMeetingFiles.directoryName))
        let again = try mac("aaaa")
        try await sync(again)
        XCTAssertEqual(again.transcript(id)?.segments.map(\.text), ["take 1", "take 1"])
        XCTAssertEqual(bucket.files(of: id), again.files(id))
    }

    func testADeletionSurvivesABrokenStateFile() async throws {
        let a = try mac("aaaa")
        let id = try a.record(people: ["Ana"])
        try await sync(a)
        try a.delete(id)
        try Data().write(to: R2SyncQueueStore(directory: a.directory).file)
        let again = try mac("aaaa")
        try await sync(again)
        XCTAssertEqual(again.ids, [], "the deleted meeting is back")
    }

    func testATitleSurvivesABrokenStateFile() async throws {
        let a = try mac("aaaa")
        let id = try a.record(people: ["Ana"], title: "Old")
        try await sync(a)
        try a.setTitle("New", of: id)
        try Data().write(to: R2SyncQueueStore(directory: a.directory).file)
        let again = try mac("aaaa")
        try await sync(again)
        XCTAssertEqual(again.title(id), "New")
    }

    // MARK: - A full disk

    func testADeletionOnAFullDiskDoesNotComeBack() async throws {
        let a = try mac("aaaa")
        let id = try a.record(people: ["Ana"])
        try await sync(a)
        // r2-sync.json cannot be written; removing files works.
        try setPermissions(0o555, a.directory)
        try a.delete(id)
        try setPermissions(0o755, a.directory)
        XCTAssertEqual(a.ids, [])
        let again = try mac("aaaa")
        // Or once another Mac has written index.json.
        time += MeetingSync.fullCheckInterval + 1
        try await sync(again)
        XCTAssertEqual(again.ids, [], "the deleted meeting is back")
    }

    func testAMeetingThatDidNotFitComesOnceThereIsRoom() async throws {
        let (a, b) = (try mac("aaaa"), try mac("bbbb"))
        let id = try a.record(people: ["Ana"], title: "One")
        try await sync(a)
        // The plan fits, and its files do not.
        let plan = b.directory.appendingPathComponent("\(SyncedMeetingFiles.directoryName)/changes/\(id)/change.json").path
        MeetingStore.beforeWrite = { if FileManager.default.fileExists(atPath: plan) { throw POSIXError(.ENOSPC) } }
        do { try await b.run(); XCTFail("the disk is not full") } catch { b.sync.failed("\(error)") }
        MeetingStore.beforeWrite = nil
        XCTAssertEqual(b.ids, [])
        try await sync(b)
        XCTAssertEqual(b.title(id), "One")
    }

    func testADeletedMeetingDoesNotComeBackFromAChangeThatFailed() async throws {
        let (a, b) = (try mac("aaaa"), try mac("bbbb"))
        let id = try a.record(people: ["Ana"])
        try await sync(a)
        try setPermissions(0o555, b.root)
        do { try await b.run(); XCTFail("the disk is not full") } catch { b.sync.failed("\(error)") }
        try setPermissions(0o755, b.root)
        try a.delete(id)
        try await sync(a, b)
        XCTAssertEqual(b.ids, [])
        let again = try mac("bbbb")
        XCTAssertEqual(again.ids, [], "the deleted meeting is back until the next sync, and for good when the sync is off")
    }

    func testATitleGivenAfterAFullDiskIsThereAtTheNextLaunch() async throws {
        let a = try mac("aaaa")
        let id = try a.record(people: ["Ana"], title: "Old")
        try await sync(a)
        try copy("aaaa", to: "bbbb")
        let b = try mac("bbbb")
        try b.setTitle("From B", of: id)
        try await sync(b)
        try setPermissions(0o555, a.folder(id))
        do { try await a.run(); XCTFail("the disk is not full") } catch { a.sync.failed("\(error)") }
        try setPermissions(0o755, a.folder(id))
        try a.setTitle("Newest", of: id)
        let again = try mac("aaaa")
        XCTAssertEqual(again.title(id), "Newest")
    }

    // MARK: - An old version that is a copy of this Mac

    func testAnOldVersionWithAnOldCopyTakesNoTextOrTitleAway() async throws {
        continueAfterFailure = true
        let first = try mac("aaaa")
        let id = try first.record(people: ["Ana"], isOld: true, title: "Old")
        // Migration Assistant. Only the new Mac gets this version.
        try copy("aaaa", to: "bbbb")
        var old = OldMac(directory: root.appendingPathComponent("bbbb"))
        try await sync(first)
        try first.setTitle("New", of: id)
        try first.startPass(id)
        try first.endPass(id, take: 1)
        try await sync(first)
        let text = try XCTUnwrap(first.transcript(id)?.segments.map(\.text))
        // 今すぐ同期 on the old one.
        old.pending = [id]
        try await old.upload(to: bucket) {}
        try await sync(first)
        XCTAssertEqual(first.title(id), "New")
        XCTAssertEqual(first.transcript(id)?.segments.map(\.text), text)
    }

    /// The Mac that did not record the meeting leaves it to the one that did.
    func testAnOldCopyDoesNotReachAnotherMacEither() async throws {
        let first = try mac("aaaa"), other = try mac("cccc")
        let id = try first.record(people: ["Ana"], isOld: true, title: "Old")
        try copy("aaaa", to: "bbbb")
        var old = OldMac(directory: root.appendingPathComponent("bbbb"))
        try await sync(first)
        try first.setTitle("New", of: id)
        try await sync(first, other)
        old.pending = [id]
        try await old.upload(to: bucket) {}
        try await sync(other)
        XCTAssertEqual(other.title(id), "New")
        try await sync(first, other)
        XCTAssertEqual([first.title(id), other.title(id)], ["New", "New"])
        XCTAssertEqual(bucket.index?.meetings.first?.title, "New")
        // What only an old Mac has is its own to change.
        old = OldMac(directory: root.appendingPathComponent("dddd"))
        let theirs = try mac("dddd").record(people: ["Ben"], isOld: true, startedAt: time.addingTimeInterval(60), title: "One")
        old.pending = [theirs]
        try await old.upload(to: bucket) {}
        try await sync(first)
        XCTAssertEqual(first.title(theirs), "One")
        try MeetingStore.setTitle("Two", in: old.root.appendingPathComponent(theirs))
        try await old.upload(to: bucket) {}
        try await sync(first)
        XCTAssertEqual(first.title(theirs), "Two")
    }

    // MARK: - Backups

    /// Until the deletion has gone out, a folder that is there again was put back by the user.
    func testAMeetingPutBackBeforeTheOthersHeardStays() async throws {
        let (a, b) = (try mac("aaaa"), try mac("bbbb"))
        let id = try a.record(people: ["Ana"], title: "One")
        try await sync(a, b)
        try FileManager.default.copyItem(at: a.folder(id), to: root.appendingPathComponent("backup"))
        try a.delete(id)
        try FileManager.default.copyItem(at: root.appendingPathComponent("backup"), to: a.folder(id))
        let again = try mac("aaaa")
        try await sync(again, b)
        XCTAssertEqual([again.ids, b.ids], [[id], [id]])
        XCTAssertTrue(again.hasAudio(id))
        XCTAssertFalse(bucket.keys.contains { $0.hasPrefix("deleted/") })
        try again.delete(id)
        try await sync(again, b)
        XCTAssertEqual([again.ids, b.ids], [[], []])
    }

    func testUploadedIsToldOnceAlsoAfterABackupIsPutBack() async throws {
        let a = try mac("aaaa")
        let id = try a.record(people: ["Ana"])
        try copy("aaaa", to: "backup")
        try await sync(a)
        var told = Set(a.webhooks.deliveries.filter { $0.event == .uploaded }.map(\.id.message))
        XCTAssertEqual(told.count, 1)
        try FileManager.default.removeItem(at: a.directory)
        try copy("backup", to: "aaaa")
        let again = try mac("aaaa")
        try await sync(again)
        told.formUnion(again.webhooks.deliveries.filter { $0.event == .uploaded && $0.meetingId == id }.map(\.id.message))
        XCTAssertEqual(told.count, 1)
    }

    // MARK: - Files damaged on one Mac

    func testADamagedCopyIsMadeWholeAgain() async throws {
        let (a, b) = (try mac("aaaa"), try mac("bbbb"))
        let id = try a.record(people: ["Ana"], title: "One")
        try await sync(a, b)
        try Data().write(to: b.folder(id).appendingPathComponent("meeting.json"))
        let again = try mac("bbbb")
        try await again.run(isFull: true)
        XCTAssertEqual(again.title(id), "One", "this Mac never shows the meeting again")
    }

    func testADamagedCopyDamagesNoOtherMac() async throws {
        let (a, b) = (try mac("aaaa"), try mac("bbbb"))
        let id = try a.record(people: ["Ana", "Ben"])
        try await sync(a, b)
        try Data().write(to: b.folder(id).appendingPathComponent("speakers.jsonl"))
        let again = try mac("bbbb")
        try await again.run(isFull: true)
        try await sync(a)
        XCTAssertEqual(MeetingStore.readSpeakerCues(in: a.folder(id)).compactMap(\.name), ["Ana", "Ben"])
    }

    func testAFileThatCannotBeReadStopsNoOtherMeeting() async throws {
        let (a, b) = (try mac("aaaa"), try mac("bbbb"))
        let one = try a.record(people: ["Ana"])
        try await sync(a, b)
        try setPermissions(0, b.folder(one).appendingPathComponent("transcript.json"))
        time += MeetingSync.fullCheckInterval + 1
        let two = try a.record(people: ["Ben"])
        try await sync(a)
        try? await b.run()
        XCTAssertEqual(b.ids, [one, two].sorted())
    }

    // MARK: - Clocks and IDs

    func testAClockThatWasAheadHoldsNoMeetingBackForever() async throws {
        var stops = false
        let a = try mac("aaaa") { moment in
            if case .after(_, let key) = moment, key.hasSuffix("meeting.json"), stops { throw R2Error.network("offline") }
        }
        var ahead: TimeInterval = 5 * 365 * 86_400
        let b = try mac("bbbb", clock: { [unowned self] in time.addingTimeInterval(ahead) })
        let id = try a.record(people: ["Ana"])
        try await sync(a, b)
        try a.setTitle("Late", of: id)
        stops = true
        do { try await a.run(); XCTFail() } catch {}
        try await b.run(isFull: true)
        XCTAssertNil(b.title(id))
        ahead = 0
        time += 30 * 86_400
        try await b.run(isFull: true)
        XCTAssertEqual(b.title(id), "Late")
    }

    /// The hour that comes twice, or a clock that starts over.
    func testANewRecordingNeverGetsTheIDOfADeletedOne() async throws {
        let a = try mac("aaaa")
        let id = try a.record(people: ["Ana"])
        try await sync(a)
        try a.delete(id)
        // Not sent yet. A recording of the same second begins, and the app crashes in the middle.
        let (new, folder) = try MeetingStore.createFolder(id: MeetingStore.makeID(startedAt: time, on: a.identity), in: a.root, avoiding: a.sync.deletedMeetings)
        try Data("audio".utf8).write(to: folder.appendingPathComponent(MeetingStore.micFileName))
        try MeetingStore.write(MeetingRecord(id: new, state: .recording, startedAt: time, sampleRate: 48_000, devices: .init(mic: "Mic", system: "System"),
                                             recordedBy: a.identity.id), to: folder)
        let again = try mac("aaaa")
        XCTAssertEqual(again.ids, [new], "the new recording is gone with its audio")
    }

    /// The Mac that deleted it knows; the bucket forgot its marks.
    func testADeletedMeetingStaysAwayFromAnEmptiedBucket() async throws {
        let a = try mac("aaaa")
        let id = try a.record(people: ["Ana"])
        try await sync(a)
        try copy("aaaa", to: "bbbb")
        try a.delete(id)
        try await sync(a)
        for key in bucket.keys { bucket.delete(key) }
        let (b, c) = (try mac("bbbb"), try mac("cccc"))
        try await sync(a, b, a, c)
        XCTAssertEqual([b.ids, c.ids], [[], []])
    }

    /// Up to 0.10, two Macs that began in the same second made one ID. One of them crashed.
    func testTwoRecordingsWithOneOldIDStayWhenOneHasNoEnd() async throws {
        let (a, b) = (try mac("aaaa"), try mac("bbbb"))
        let id = try a.record(people: ["Ana"], isOld: true)
        XCTAssertEqual(try b.record(people: ["Ben"], isOld: true), id)
        var record = try XCTUnwrap(b.record(id))
        (record.endedAt, record.state) = (nil, .interrupted)
        try MeetingStore.write(record, to: b.folder(id))
        try await sync(a, b, a)
        for person in ["Ana", "Ben"] {
            XCTAssertTrue(a.ids.contains { a.people($0).contains(person) }, "\(person) is on neither Mac: \(a.ids.map { a.people($0) }), \(b.ids.map { b.people($0) })")
        }
    }

    // MARK: - No room for what a meeting was before

    func testNoRoomForTheBaseReplacesNoNameOfAnotherMac() async throws {
        let a = try mac("aaaa")
        let id = try a.record(people: ["Ana"], title: "One")
        try await sync(a)
        try copy("aaaa", to: "bbbb")
        let b = try mac("bbbb")
        try b.rename("Ana", to: "Cy", in: id)
        try await sync(b)
        // The five files of the copy do not fit any more, meeting.json does.
        let bases = a.directory.appendingPathComponent(SyncedMeetingFiles.directoryName)
        try FileManager.default.createDirectory(at: bases, withIntermediateDirectories: true)
        try setPermissions(0o555, bases)
        try a.setTitle("Two", of: id)
        try setPermissions(0o755, bases)
        try await sync(a, b)
        XCTAssertEqual(b.title(id), "Two")
        XCTAssertEqual(b.people(id), ["Cy"])
    }
}

/// The same kinds of trouble, where nothing was wrong. It should stay so.
@MainActor
final class SyncLossHeldTests: XCTestCase {
    private var root: URL!
    private var bucket: FakeBucket!
    private var time = Date(timeIntervalSince1970: 1_798_000_000)

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-held-\(UUID().uuidString)")
        bucket = FakeBucket()
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    private func mac(_ name: String, named bucketName: String = "test") throws -> FakeMac {
        try FakeMac(name, in: root.appendingPathComponent(name), remote: FakeRemote(bucket: bucket), bucketName: bucketName, now: { [unowned self] in time })
    }

    private func sync(_ macs: FakeMac...) async throws { for mac in macs { try await mac.run() } }

    func testAnOldBackupOfAllDataBringsNothingBackAndLosesNothing() async throws {
        let (a, b) = (try mac("aaaa"), try mac("bbbb"))
        let (kept, gone) = (try a.record(people: ["Ana"], title: "Old", lasting: 60), try a.record(people: ["Ben"], id: "20260101-000000-aaaa"))
        try a.changeFolders { $0.create(named: "One", id: "F1") }
        try await sync(a, b)
        try FileManager.default.copyItem(at: a.directory, to: root.appendingPathComponent("backup"))
        try a.setTitle("New", of: kept)
        try a.delete(gone)
        try b.changeFolders { $0.create(named: "Two", id: "F2") }
        time += 100
        let later = try a.record(people: ["Cy"])
        try await sync(a, b, a)
        time += 90 * 86_400
        try FileManager.default.removeItem(at: a.directory)
        try FileManager.default.copyItem(at: root.appendingPathComponent("backup"), to: a.directory)
        let again = try mac("aaaa")
        try await sync(again, b, again)
        XCTAssertEqual([again.ids, b.ids], [[kept, later].sorted(), [kept, later].sorted()])
        XCTAssertEqual([again.title(kept), b.title(kept)], ["New", "New"])
        XCTAssertEqual(again.folders.folders.map(\.id), ["F1", "F2"])
        XCTAssertEqual(again.sync.recorder(of: again.record(later)!), .thisMac)
        XCTAssertFalse(b.webhooks.deliveries.contains { $0.event == .uploaded })
    }

    func testABrokenStateFileAloneDeletesNothing() async throws {
        let (a, b) = (try mac("aaaa"), try mac("bbbb"))
        let ids = [try a.record(people: ["Ana"], title: "One"), try b.record(people: ["Ben"], title: "Two")].sorted()
        try a.changeFolders { $0.move(ids[0], to: $0.create(named: "One", id: "F1")) }
        try await sync(a, b, a)
        for text in ["", "{", "{}", #"{"version":7}"#, #"{"version":1,"pendingUpserts":[],"pendingDeletes":[],"foldersDirty":false,"indexDirty":false,"shared":5}"#] {
            for name in ["aaaa", "bbbb"] { try Data(text.utf8).write(to: R2SyncQueueStore(directory: root.appendingPathComponent(name)).file) }
            let (a2, b2) = (try mac("aaaa"), try mac("bbbb"))
            try await sync(a2, b2, a2, b2)
            for mac in [a2, b2] {
                XCTAssertEqual(mac.ids, ids, text)
                XCTAssertEqual(mac.folders.meetings, [ids[0]: "F1"], text)
                XCTAssertEqual(Set(ids.compactMap(mac.title)), ["One", "Two"], text)
            }
            XCTAssertTrue(a2.hasAudio(ids[0]) && b2.hasAudio(ids[1]))
        }
    }

    func testADeletionThatFailsKeepsAChangeNotSentYet() async throws {
        let a = try mac("aaaa")
        let id = try a.record(people: ["Ana"], title: "One")
        try await sync(a)
        try a.setTitle("Two", of: id)
        try a.sync.willDelete(id, isOn: true)
        a.sync.keeps(id)
        try await sync(a)
        XCTAssertEqual(a.title(id), "Two")
        XCTAssertEqual(bucket.index?.meetings.first?.title, "Two")
        XCTAssertFalse(bucket.keys.contains { $0.hasPrefix("deleted/") })
    }

    func testWeeksWithoutSyncOnBothSides() async throws {
        let (a, b) = (try mac("aaaa"), try mac("bbbb"))
        let (one, two) = (try a.record(people: ["Ana"], title: "One"), try b.record(people: ["Ben"], title: "Two"))
        try await sync(a, b, a)
        try a.changeFolders { $0.move(one, to: $0.create(named: "A", id: "FA")) }
        try a.setTitle("One again", of: one)
        time += 60 * 86_400
        try b.delete(two)
        try b.changeFolders { $0.create(named: "B", id: "FB") }
        let three = try b.record(people: ["Cy"])
        try await sync(b)
        let again = try mac("aaaa")
        try await sync(again, b)
        for mac in [again, b] {
            XCTAssertEqual(mac.ids, [one, three].sorted())
            XCTAssertEqual(mac.title(one), "One again")
            XCTAssertEqual(Set(mac.folders.folders.map(\.id)), ["FA", "FB"])
        }
    }

    func testAnotherNameForTheSameBucketLosesNothing() async throws {
        let (a, b) = (try mac("aaaa"), try mac("bbbb"))
        let id = try a.record(people: ["Ana"], title: "One")
        let gone = try b.record(people: ["Ben"])
        try await sync(a, b, a)
        let again = try mac("aaaa", named: "TEST")
        try again.setTitle("Two", of: id)
        try b.delete(gone)
        try await sync(b, again, b)
        XCTAssertEqual([again.ids, b.ids], [[id], [id]])
        XCTAssertEqual(b.title(id), "Two")
    }

    func testALineWithTheWrongFilesTakesNothingAway() async throws {
        let (a, b) = (try mac("aaaa"), try mac("bbbb"))
        let id = try a.record(people: ["Ana"], title: "One")
        try await sync(a, b)
        let files = a.files(id)
        for etags in [[:], ["meeting.json": files["meeting.json"]!.md5], ["meeting.json": "0", "transcript.json": "0"], ["../x": "1"]] as [[String: String]] {
            var index = bucket.index!
            index.meetings[0].etags = etags
            _ = try bucket.put(try R2JSON.makeEncoder().encode(index), at: "index.json", condition: nil)
            try await sync(b, a, b)
            XCTAssertEqual([a.files(id), b.files(id)], [files, files], "\(etags)")
        }
    }

    func testTwoMacsThatDeleteTheSameMeetingTellItOnce() async throws {
        let a = try mac("aaaa")
        let id = try a.record(people: ["Ana"])
        try await sync(a)
        try FileManager.default.copyItem(at: a.directory, to: root.appendingPathComponent("bbbb"))
        let b = try mac("bbbb")
        try a.delete(id)
        // Within one second both marks are the same bytes, and both Macs tell.
        time += 2
        try b.delete(id)
        try await sync(b, a, b)
        XCTAssertEqual((a.webhooks.deliveries + b.webhooks.deliveries).filter { $0.event == .deleted }.count, 1)
        XCTAssertEqual([a.ids, b.ids], [[], []])
    }
}
