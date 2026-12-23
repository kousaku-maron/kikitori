import KikitoriR2
import SpeakerCues
import XCTest
@testable import MeetingCore
@testable import MeetingFakes

/// More ways to lose data or get deleted data back: a Mac filled from another, a Mac that stays on 0.10,
/// marks that are none.
@MainActor
final class SyncLossMoreTests: XCTestCase {
    private var root: URL!
    private var bucket: FakeBucket!
    private var time = Date(timeIntervalSince1970: 1_798_000_000)

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-loss2-\(UUID().uuidString)")
        bucket = FakeBucket()
    }

    override func tearDown() async throws {
        MeetingStore.beforeWrite = nil
        try? FileManager.default.removeItem(at: root)
    }

    private func mac(_ name: String, of other: FakeBucket? = nil, named bucketName: String = "test",
                     pass: @escaping @MainActor @Sendable (FakeRemote.Moment) async throws -> Void = { _ in }) throws -> FakeMac {
        try FakeMac(name, in: root.appendingPathComponent(name), remote: FakeRemote(bucket: other ?? bucket, pass: pass), bucketName: bucketName,
                    now: { [unowned self] in time })
    }

    private func sync(_ macs: FakeMac...) async throws { for mac in macs { try await mac.run() } }
    private func copy(_ from: String, to: String) throws { try FileManager.default.copyItem(at: root.appendingPathComponent(from), to: root.appendingPathComponent(to)) }
    private func text(_ mac: FakeMac, _ id: String) -> [String]? { mac.transcript(id)?.segments.map(\.text) }
    private func breakState(_ mac: FakeMac) throws { try Data().write(to: R2SyncQueueStore(directory: mac.directory).file) }

    // MARK: - Several buckets

    /// One Mac and nobody else. The base is from the other bucket.
    func testTextAndNamesMadeWithAnotherBucketAreNotReplacedByTheOldOnes() async throws {
        let a = try mac("aaaa")
        let id = try a.record(people: ["Ana", "Ben"], title: "One")
        try await sync(a)
        let other = FakeBucket()
        let there = try mac("aaaa", of: other, named: "other")
        try await sync(there)
        try there.startPass(id)
        try there.endPass(id, take: 1)
        try there.rename("Ana", to: "Cy", in: id)
        try await sync(there)
        let made = text(there, id)
        // Not sent any more before the settings change back.
        try there.setTitle("Two", of: id)
        let back = try mac("aaaa")
        try await sync(back)
        XCTAssertEqual(back.title(id), "Two")
        XCTAssertEqual(back.people(id), ["Ben", "Cy"])
        XCTAssertEqual(text(back, id), made)
    }

    /// The new bucket never worked, so the sync went off again.
    func testADeletionAfterAnotherBucketFailedDoesNotComeBack() async throws {
        let a = try mac("aaaa")
        let id = try a.record(people: ["Ana"])
        try await sync(a)
        let there = try mac("aaaa", of: FakeBucket(), named: "other") { _ in throw R2Error.s3Unauthorized(status: 403, bucket: "other") }
        do { try await there.run(); XCTFail() } catch { there.sync.failed("\(error)") }
        there.isOn = false
        XCTAssertTrue(there.sync.isShared(id), "the dialog says that it goes from here only")
        try there.delete(id)
        let back = try mac("aaaa")
        try await sync(back)
        XCTAssertEqual(back.ids, [], "the deleted meeting is back")
    }

    // MARK: - Which Mac recorded it

    /// Recorded with this version and never synced. The audio went after its time, and then everything
    /// moved to a new Mac, which syncs.
    func testMeetingsFromAnOldMacWithoutAudioAreNotTakenForCopies() async throws {
        let old = try mac("aaaa")
        let id = try old.record(people: ["Ana"], title: "One")
        try MeetingStore.deleteAudio(in: old.folder(id))
        // Only a call in Google Meet leaves this one.
        try FileManager.default.removeItem(at: old.folder(id).appendingPathComponent(MeetingStore.micStateFileName))
        try copy("aaaa", to: "bbbb")
        let new = try mac("bbbb")
        XCTAssertFalse(new.sync.recorder(of: new.record(id)!).isCopy)
        try await sync(new)
        XCTAssertFalse(new.sync.recorder(of: new.record(id)!).isCopy, "nobody can name, file, or delete it any more")
        XCTAssertEqual(bucket.index?.meetings.map(\.id), [id], "no other Mac ever gets it")
        try new.setTitle("Two", of: id)
        try await new.run(isFull: true)
        let c = try mac("cccc")
        try await sync(c)
        XCTAssertEqual(c.title(id), "Two")
    }

    /// The old Mac goes on with 0.10 and records there. The new one, filled from it, has this version.
    func testWhatTheRecordingMacDoesWith010IsNotUndoneByItsCopy() async throws {
        let c = try mac("cccc")
        let id = try c.record(people: ["Ana"], isOld: true, title: "Old")
        try FileManager.default.removeItem(at: R2SyncQueueStore(directory: c.directory).file)
        try copy("cccc", to: "bbbb")
        var old = OldMac(directory: c.directory)
        let b = try mac("bbbb")
        try await sync(b)
        // On the old Mac, in 0.10: a new final pass and a title.
        try MeetingStore.setTitle("New", in: c.folder(id))
        var transcript = try XCTUnwrap(c.transcript(id))
        transcript.segments = [TranscriptSegment(speaker: .other, start: 1, end: 2, text: "better", name: "Ana")]
        try MeetingStore.write(transcript, record: c.record(id)!, to: c.folder(id))
        old.pending = [id]
        try await old.upload(to: bucket) {}
        try await sync(b)
        // Now it gets this version too.
        try Data(#"{"version":1,"pendingUpserts":[],"pendingDeletes":[],"foldersDirty":false,"indexDirty":false,"lastSyncedAt":"2026-12-23T06:00:00Z"}"#.utf8)
            .write(to: R2SyncQueueStore(directory: c.directory).file)
        let updated = try mac("cccc")
        try await sync(updated, b)
        XCTAssertEqual(updated.title(id), "New")
        XCTAssertEqual(text(updated, id), ["better"])
    }

    /// 0.10 on a third Mac only rewrites index.json. The files are from this version.
    func testAnIndexOf010DoesNotMakeATitleOfThisVersionOutdated() async throws {
        let c = try mac("cccc")
        let id = try c.record(people: ["Ana"], isOld: true, title: "Old")
        try FileManager.default.removeItem(at: R2SyncQueueStore(directory: c.directory).file)
        try copy("cccc", to: "aaaa")
        try copy("cccc", to: "bbbb")
        let old = OldMac(directory: c.directory)
        let (a, b) = (try mac("aaaa"), try mac("bbbb"))
        try await sync(a, b)
        try b.setTitle("From B", of: id)
        try await sync(b)
        try await old.upload(to: bucket) {}
        try await sync(a, b)
        XCTAssertEqual([a.title(id), b.title(id)], ["From B", "From B"])
    }

    // MARK: - Marks that are none

    func testAMarkThatIsNoneNeverBecomesARealOne() async throws {
        for text in ["", "no mark", #"{"version":2,"id":"x"}"#] {
            root = root.appendingPathComponent("next")
            bucket = FakeBucket()
            let (a, b) = (try mac("aaaa"), try mac("bbbb"))
            let id = try a.record(people: ["Ana"], title: "One")
            try await sync(a, b)
            _ = try bucket.put(Data(text.utf8), at: "deleted/\(id).json", condition: nil)
            try await a.run(isFull: true)
            try await b.run(isFull: true)
            XCTAssertEqual([a.ids, b.ids], [[id], [id]])
            // Another bucket, or the same one emptied.
            bucket = FakeBucket()
            let (a2, b2) = (try mac("aaaa", named: "new"), try mac("bbbb", named: "new"))
            try await sync(a2, b2, a2)
            XCTAssertEqual([a2.ids, b2.ids], [[id], [id]], "nobody deleted it: \(text)")
            XCTAssertFalse(a2.sync.deletedMeetings.contains(id), text)
        }
    }

    // MARK: - Damaged files

    func testADeletionWithoutSyncSurvivesALostStateFile() async throws {
        let a = try mac("aaaa")
        let id = try a.record(people: ["Ana"])
        try await sync(a)
        try breakState(a)
        let off = try mac("aaaa")
        off.isOn = false
        try off.delete(id)
        let again = try mac("aaaa")
        try await sync(again)
        XCTAssertEqual(again.ids, [], "the deleted meeting is back")
    }

    func testHalfASpeakerFileReachesNoOtherMac() async throws {
        let (a, b) = (try mac("aaaa"), try mac("bbbb"))
        let id = try a.record(people: ["Ana", "Ben", "Cy"])
        try await sync(a, b)
        let file = b.folder(id).appendingPathComponent("speakers.jsonl"), whole = try Data(contentsOf: file)
        try whole.prefix(whole.count / 2).write(to: file)
        try await b.run(isFull: true)
        try await sync(a)
        XCTAssertEqual(MeetingStore.readSpeakerCues(in: a.folder(id)).compactMap(\.name), ["Ana", "Ben", "Cy"])
    }

    func testAMissingTranscriptComesBackFromTheBucket() async throws {
        let (a, b) = (try mac("aaaa"), try mac("bbbb"))
        let id = try a.record(people: ["Ana"])
        try await sync(a, b)
        try FileManager.default.removeItem(at: b.folder(id).appendingPathComponent("transcript.json"))
        try await b.run(isFull: true)
        XCTAssertNotNil(b.transcript(id))
    }

    func testAQuitAfterTheBaseDidNotFitUndoesNoOtherName() async throws {
        let a = try mac("aaaa")
        let id = try a.record(people: ["Ana"], title: "One")
        try await sync(a)
        try copy("aaaa", to: "bbbb")
        let b = try mac("bbbb")
        try b.rename("Ana", to: "Cy", in: id)
        try await sync(b)
        // The base is larger than r2-sync.json and meeting.json, which still fit.
        let bases = a.directory.appendingPathComponent("r2-base/meetings").path
        MeetingStore.beforeWrite = {
            if try FileManager.default.contentsOfDirectory(atPath: bases).contains(where: { $0.hasSuffix(".tmp") }) { throw POSIXError(.ENOSPC) }
        }
        try a.setTitle("Two", of: id)
        MeetingStore.beforeWrite = nil
        XCTAssertEqual(a.title(id), "Two")
        XCTAssertFalse(FileManager.default.fileExists(atPath: a.directory.appendingPathComponent("r2-base/meetings/\(id)").path))
        let again = try mac("aaaa")
        try await sync(again, b)
        XCTAssertEqual(b.people(id), ["Cy"])
    }

    // MARK: - More

    func testADeletionWhileTheBucketNameWasWrongReachesTheRightOne() async throws {
        let (a, b) = (try mac("aaaa"), try mac("bbbb"))
        let id = try a.record(people: ["Ana"])
        try await sync(a, b)
        let there = try mac("aaaa", named: "wrong") { _ in throw R2Error.s3Unauthorized(status: 403, bucket: "wrong") }
        do { try await there.run(); XCTFail() } catch { there.sync.failed("\(error)") }
        try there.delete(id)
        let back = try mac("aaaa")
        try await sync(back, b)
        XCTAssertEqual([back.ids, b.ids], [[], []])
    }

    func testACopyChangedInAnotherBucketKeepsTheNewTitle() async throws {
        let (a, b) = (try mac("aaaa"), try mac("bbbb"))
        let id = try b.record(people: ["Ana"], title: "One")
        try await sync(b, a)
        let other = FakeBucket()
        let (a2, b2) = (try mac("aaaa", of: other, named: "other"), try mac("bbbb", of: other, named: "other"))
        try b2.setTitle("Two", of: id)
        try await sync(b2, a2)
        XCTAssertEqual(a2.title(id), "Two")
        let (a3, b3) = (try mac("aaaa"), try mac("bbbb"))
        try await sync(a3, b3, a3)
        XCTAssertEqual([a3.title(id), b3.title(id)], ["Two", "Two"])
    }

    /// Everything is moved to a new Mac after the old one had synced.
    func testANewMacFilledFromOneThatSyncedOwnsItsMeetings() async throws {
        let old = try mac("aaaa")
        let id = try old.record(people: ["Ana"], title: "One")
        try MeetingStore.deleteAudio(in: old.folder(id))
        try? FileManager.default.removeItem(at: old.folder(id).appendingPathComponent(MeetingStore.micStateFileName))
        try await sync(old)
        try copy("aaaa", to: "bbbb")
        let new = try mac("bbbb")
        try await sync(new)
        XCTAssertFalse(new.sync.recorder(of: new.record(id)!).isCopy)
    }

    /// Not data, but a promise too: found by the seeds 1005101 and 1005116 of the simulation.
    func testAnUploadIsToldAfterAVisitToAnotherBucket() async throws {
        let a = try mac("aaaa") { moment in
            if case .before(isWrite: true, key: R2Layout.indexKey) = moment { throw R2Error.s3Unauthorized(status: 403, bucket: "test") }
        }
        let id = try a.record(people: ["Ana"])
        do { try await a.run(); XCTFail() } catch {}
        let there = try mac("aaaa", named: "wrong") { _ in throw R2Error.s3Unauthorized(status: 403, bucket: "wrong") }
        do { try await there.run(); XCTFail() } catch {}
        let back = try mac("aaaa")
        try await sync(back)
        XCTAssertEqual(bucket.index?.meetings.map(\.id), [id])
        XCTAssertEqual(back.webhooks.deliveries.map(\.event), [.uploaded])
    }

    /// The answer to the write of a new folder got lost. The folder is deleted here before the next answer.
    func testAFolderDeletedBeforeItsWriteWasHeardStaysDeletedInSpiteOfAnotherBucket() async throws {
        try await deleteFolderSentUnheard { _ in
            let there = try mac("aaaa", of: FakeBucket(), named: "other")
            try await sync(there)
        }
    }

    func testAFolderDeletedBeforeItsWriteWasHeardStaysDeletedInSpiteOfASecondFailure() async throws {
        try await deleteFolderSentUnheard { fails in
            fails.before = true
            try? await fails.mac?.run()
            fails.before = false
        }
    }

    private final class Failure { var before = false, after = false, mac: FakeMac? }

    private func deleteFolderSentUnheard(_ meanwhile: (Failure) async throws -> Void) async throws {
        let failure = Failure()
        let a = try mac("aaaa") { moment in
            switch moment {
            case .before(true, R2Layout.foldersKey) where failure.before, .after(true, R2Layout.foldersKey) where failure.after: throw R2Error.network("offline")
            default: break
            }
        }
        failure.mac = a
        try await sync(a)
        try a.changeFolders { $0.create(named: "One", id: "F1") }
        failure.after = true
        try? await a.run()
        failure.after = false
        XCTAssertEqual(bucket.folders?.folders.map(\.id), ["F1"], "the bucket has it, and this Mac does not know")
        try a.changeFolders { $0.delete("F1") }
        try await meanwhile(failure)
        let again = try mac("aaaa")
        try await sync(again)
        XCTAssertEqual(again.folders.folders.map(\.id), [])
        XCTAssertEqual(bucket.folders?.folders.map(\.id), [])
    }

    /// Both Macs gave one person a name, and the text is another one meanwhile. Only what the meeting was
    /// before tells that the two names are of one person.
    func testANameGivenBeforeAnotherBucketIsOfTheSamePersonAfterIt() async throws { try await nameOnePersonTwice(before: true) }
    func testANameGivenInAnotherBucketIsOfTheSamePersonAfterIt() async throws { try await nameOnePersonTwice(before: false) }

    private func nameOnePersonTwice(before: Bool) async throws {
        let (a, b) = (try mac("aaaa"), try mac("bbbb"))
        let id = try a.record(people: ["Ana", "Ben"])
        try await sync(a, b)
        // The recorder has the new text, so the other Mac is the one that moves.
        if before { try b.rename("Ana", to: "Anna", in: id) }
        let there = try mac("bbbb", of: FakeBucket(), named: "other")
        try await sync(there)
        if !before {
            try there.rename("Ana", to: "Anna", in: id)
            try await sync(there)
        }
        try a.rename("Ana", to: "Annie", in: id)
        try a.startPass(id)
        try a.endPass(id, take: 2)
        try await sync(a)
        let back = try mac("bbbb")
        try await sync(back, a, back)
        XCTAssertEqual(a.people(id), ["Anna", "Ben"])
        XCTAssertEqual(back.people(id), a.people(id))
    }

    func testNothingOfADeletedMeetingStaysOnThisMac() async throws {
        let a = try mac("aaaa")
        let id = try a.record(people: ["Ana"], title: "One")
        try await sync(a)
        try a.rename("Ana", to: "Annie", in: id)
        let there = try mac("aaaa", of: FakeBucket(), named: "other")
        try await sync(there)
        try there.setTitle("Two", of: id)
        func kept() -> [String] {
            let own = there.directory.appendingPathComponent(SyncedMeetingFiles.directoryName)
            return ((try? FileManager.default.subpathsOfDirectory(atPath: own.path)) ?? []).filter { $0.contains(id) && $0.hasSuffix("meeting.json") }
        }
        XCTAssertFalse(kept().isEmpty)
        try there.delete(id)
        XCTAssertEqual(kept(), [])
    }

    // MARK: - What a long random run found

    func testUploadedIsToldAfterAQuitAndAChangeThatChangesNothing() async throws {
        var isQuitting = false
        let a = try mac("aaaa") { moment in
            guard isQuitting, case .after(true, R2Layout.indexKey) = moment else { return }
            throw R2Error.network("offline")
        }
        try await sync(a)
        let id = try a.record(people: ["Ana"], title: "One")
        isQuitting = true
        try? await a.run()
        let again = try mac("aaaa")
        try again.setTitle("One", of: id)
        try await sync(again)
        XCTAssertEqual(again.webhooks.deliveries.map(\.event), [.uploaded])
    }

    /// The other Mac's mark arrives at the moment when the user deletes the meeting here too.
    func testAMeetingDeletedOnTwoMacsIsToldOnce() async throws {
        let a = try mac("aaaa")
        let id = try a.record(people: ["Ana"])
        try await sync(a)
        var here: FakeMac?
        let b = try mac("bbbb") { moment in
            guard case .before(false, R2Layout.markKey(id: id)) = moment, let mac = here else { return }
            here = nil
            try mac.delete(id)
        }
        try await sync(b)
        try a.delete(id)
        try await sync(a)
        time += 60
        here = b
        try await sync(b, a, b)
        XCTAssertNil(here, "the mark was not read")
        XCTAssertEqual([a, b].flatMap(\.webhooks.deliveries).filter { $0.event == .deleted }.count, 1)
    }

    /// The upload broke off before participants.json. Another Mac took what was there and named somebody.
    func testANameGivenBeforeTheListOfPeopleArrivedIsAlsoInIt() async throws {
        var isCut = true
        let a = try mac("aaaa") { moment in
            if isCut, case .before(true, let key) = moment, key.hasSuffix("participants.json") { throw R2Error.network("offline") }
        }
        let b = try mac("bbbb")
        let id = try a.record(people: ["Ana", "Ben"], silent: ["Cy"])
        try? await a.run()
        try? await b.run(isFull: true)
        time += 660
        try? await b.run(isFull: true)
        XCTAssertEqual(b.ids, [id])
        try b.rename("Ana", to: "Annie", in: id)
        isCut = false
        try await sync(a, b, a)
        XCTAssertEqual(a.people(id), ["Annie", "Ben", "Cy"])
        XCTAssertEqual(b.people(id), ["Annie", "Ben", "Cy"])
    }

    /// The meeting arrived, but the note of it did not fit on the disk, and only a new title did.
    func testACopyThatGotATitleOnAFullDiskIsStillACopy() async throws {
        let (a, b) = (try mac("aaaa"), try mac("bbbb"))
        let id = try a.record(people: ["Ana"], isOld: true, id: "20261220-100000")
        try await sync(a)
        let folder = b.folder(id)
        MeetingStore.beforeWrite = { if FileManager.default.fileExists(atPath: folder.path) { throw POSIXError(.ENOSPC) } }
        try? await b.run()
        MeetingStore.beforeWrite = nil
        var record = try XCTUnwrap(b.record(id))
        record.title = "Two"
        try MeetingStore.writeAtomically(try MeetingStore.encoded(JSONValue.parse(try R2JSON.makeEncoder().encode(record))!), named: "meeting.json", in: folder)
        let again = try mac("bbbb")
        XCTAssertTrue(again.sync.recorder(of: record).isCopy)
        try await sync(again, a)
        XCTAssertEqual(a.title(id), "Two")
        XCTAssertFalse(a.sync.recorder(of: record).isCopy)
    }

    /// Two Macs wrote different files of a meeting at the same moment, so that a new name is in one only.
    func testANameThatReachedOneFileGoesIntoTheOthers() throws {
        let a = try mac("aaaa")
        let id = try a.record(people: ["Ana", "Ben"], silent: ["Cy"])
        let before = a.files(id)
        for (new, people) in [("Annie", ["Annie", "Ben", "Cy"]), (nil, ["Ana", "Ben", "Cy"])] as [(String?, Set<String>)] {
            try a.rename("Ana", to: new, in: id)
            let after = before.merging(a.files(id).filter { $0.key == "transcript.json" }) { $1 }
            for (local, remote) in [(before, after), (after, before)] {
                let merged = MeetingMerge.merge(base: before, local: local, remote: remote)
                XCTAssertFalse(String(decoding: merged["speakers.jsonl"]!, as: UTF8.self).contains("Ana"))
                XCTAssertEqual(Set(try JSONDecoder().decode(CallParticipants.self, from: merged["participants.json"]!).names), people)
            }
            for (name, data) in before { try data.write(to: a.folder(id).appendingPathComponent(name)) }
        }
    }
}
