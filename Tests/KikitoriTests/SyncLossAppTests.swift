import AppKit
import KikitoriR2
import SwiftUI
import XCTest
@testable import Kikitori
@testable import MeetingCore
@testable import MeetingFakes

/// The same with the library, the sync, and the pages of the app itself.
@MainActor
final class SyncLossAppTests: XCTestCase {
    private var root: URL!
    private let bucket = FakeBucket()

    override func setUp() async throws {
        continueAfterFailure = false
        root = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-loss-app-\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    @MainActor private struct Mac {
        let library: MeetingLibrary
        let sync: R2SyncService
        func item(_ id: String) -> MeetingLibrary.Item? { library.items.first { $0.id == id } }
    }

    /// Asked again for the same name, it is the next launch, in the order of `AppDelegate`.
    private func mac(_ name: String, isOn: Bool) throws -> Mac {
        // In the folder of the test, so that nothing of it stays in ~/Library/Preferences.
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let suite = root.appendingPathComponent("\(name)-\(UUID().uuidString)").path
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.set("Mac \(name)", forKey: MacName.key)
        let keys = InMemoryCredentials()
        keys.save("k", for: .accessKeyId)
        keys.save("s", for: .secretAccessKey)
        let directory = root.appendingPathComponent(name), identity = MacIdentity(id: name + String(repeating: "x", count: 12))
        let meetings = directory.appendingPathComponent("meetings"), folders = MeetingFolderStore(directory: directory)
        try FileManager.default.createDirectory(at: meetings, withIntermediateDirectories: true)
        let sync = R2SyncService(remote: FakeRemote(bucket: bucket), credentials: keys, defaults: defaults, queueStore: R2SyncQueueStore(directory: directory),
                                 meetingsRoot: meetings, folderStore: folders, mac: identity)
        sync.settings.endpoint = "https://account.r2.cloudflarestorage.com"
        sync.settings.bucket = "test"
        sync.settings.enabled = isOn
        let library = MeetingLibrary(root: meetings, folderStore: folders, syncHooks: sync.hooks, mac: identity) { .failure(.missingModel) }
        sync.target = library
        library.markInterruptedMeetings()
        return Mac(library: library, sync: sync)
    }

    private func record(on mac: Mac, title: String) throws -> String {
        let started = DesignSnapshots.start
        let (id, folder) = try mac.library.createFolder(startedAt: started)
        try Data(count: 5000).write(to: folder.appendingPathComponent(MeetingStore.micFileName))
        let record = MeetingRecord(id: id, state: .recording, startedAt: started, endedAt: started.addingTimeInterval(60), sampleRate: 48_000,
                                   devices: .init(mic: "Sample Mic", system: "Sample Output"), recordedBy: mac.library.mac.id)
        try MeetingStore.write(record, to: folder)
        try MeetingStore.write(Transcript(meetingId: id, pass: .final, model: "sample", language: "ja", segments: [
            TranscriptSegment(speaker: .other, start: 1, end: 2, text: "一つ目", name: "Ana"),
        ]), record: record, to: folder)
        mac.library.recordingEnded(record, live: nil, transcriber: .failure(.missingModel))
        mac.library.rename(try XCTUnwrap(mac.item(id)), to: title)
        return id
    }

    private func sync(_ macs: Mac...) async {
        for mac in macs {
            while mac.sync.isSyncing { await Task.yield() }
            await mac.sync.flush()
            while mac.sync.isSyncing { await Task.yield() }
            XCTAssertNil(mac.sync.lastError)
        }
    }

    /// The old Mac never synced. Everything went to a new one with Migration Assistant, and then the
    /// user made room on the old one. The dialog promises to delete only there.
    func testWhatWasDeletedWithoutSyncStaysOnTheOtherMacWhenTheSyncIsTurnedOn() async throws {
        var old = try mac("aaaa", isOn: false)
        let id = try record(on: old, title: "One")
        try FileManager.default.copyItem(at: root.appendingPathComponent("aaaa"), to: root.appendingPathComponent("bbbb"))
        let new = try mac("bbbb", isOn: true)
        await sync(new)
        let deletion = Deletion(.meeting, of: [try XCTUnwrap(old.item(id))], reach: old.library.deletionReach([try XCTUnwrap(old.item(id))]))
        XCTAssertFalse(deletion.message.contains("すべての Mac"), deletion.message)
        old.library.delete(deletion.items)
        // Weeks later.
        old = try mac("aaaa", isOn: true)
        await sync(old, new)
        XCTAssertEqual(new.library.items.map(\.id), [id], "the meeting is gone from the new Mac")
        XCTAssertNotNil(new.item(id)?.audioSize)
    }

    /// Nobody here ever turned the sync on.
    func testAMeetingPutBackFromABackupStaysWithoutSync() async throws {
        let a = try mac("aaaa", isOn: false)
        let id = try record(on: a, title: "One")
        let folder = try XCTUnwrap(a.item(id)?.folder), backup = root.appendingPathComponent("backup")
        try FileManager.default.copyItem(at: folder, to: backup)
        a.library.delete([a.item(id)!])
        try FileManager.default.copyItem(at: backup, to: folder)
        a.library.refresh()
        XCTAssertEqual(a.library.items.map(\.id), [id])
        let again = try mac("aaaa", isOn: false)
        XCTAssertEqual(again.library.items.map(\.id), [id], "the meeting from the backup is deleted at launch, with its audio")
    }

    /// The other Macs have this one, so the dialog says what comes.
    func testWhatWasSharedGoesEverywhereWhenTheSyncIsOnAgain() async throws {
        let (a, b) = (try mac("aaaa", isOn: true), try mac("bbbb", isOn: true))
        let id = try record(on: a, title: "One")
        await sync(a, b)
        a.sync.settings.enabled = false
        let deletion = Deletion(.meeting, of: [try XCTUnwrap(a.item(id))], reach: a.library.deletionReach([try XCTUnwrap(a.item(id))]))
        XCTAssertTrue(deletion.message.hasPrefix("「One」の録音と文字起こしを消します。同期をオンにすると、ほかの Mac からも消えます。\n元に戻せません。"), deletion.message)
        a.library.delete(deletion.items)
        XCTAssertEqual(a.library.items.map(\.id), [])
        await sync(b)
        XCTAssertEqual(b.library.items.map(\.id), [id])
        a.sync.settings.enabled = true
        await sync(a, b)
        XCTAssertEqual([a.library.items.map(\.id), b.library.items.map(\.id)], [[], []])
    }

    /// Without the note of its deletion the meeting would come back.
    func testAMeetingStaysWhenItsDeletionCannotBeKept() async throws {
        let a = try mac("aaaa", isOn: true)
        let id = try record(on: a, title: "One")
        MeetingStore.beforeWrite = { throw POSIXError(.ENOSPC) }
        defer { MeetingStore.beforeWrite = nil }
        a.library.delete([try XCTUnwrap(a.item(id))])
        XCTAssertEqual(a.library.items.map(\.id), [id])
        XCTAssertNotNil(a.item(id)?.audioSize)
        XCTAssertNotNil(a.library.deletionError)
    }

    private final class KeyWindow: NSWindow { override var canBecomeKey: Bool { true } }

    /// The name field of a folder is open, and nothing is typed in it.
    func testAFolderNameThatNobodyTypedReplacesNoOther() async throws {
        let (a, b) = (try mac("aaaa", isOn: true), try mac("bbbb", isOn: true))
        a.library.updateFolders { $0.create(named: "One", id: "F") }
        await sync(a, b)
        let guide = SetupGuide(access: FakeSetupAccess(.done, .done, .done))
        let view = MainView(recorder: Recorder(library: a.library), library: a.library, guide: guide, renaming: "F")
        let window = KeyWindow(contentRect: CGRect(x: -20000, y: -20000, width: 1000, height: 680), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertTrue(window.firstResponder is NSTextView, "the field is open")
        b.library.updateFolders { $0.rename("F", to: "Two") }
        await sync(b, a)
        XCTAssertEqual(a.library.folders.folders.map(\.name), ["Two"])
        window.makeFirstResponder(nil)
        try await Task.sleep(for: .milliseconds(500))
        await sync(a, b)
        XCTAssertEqual(b.library.folders.folders.map(\.name), ["Two"])
    }
}
