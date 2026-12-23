import KikitoriR2
import SwiftUI
import XCTest
@testable import Kikitori

/// The library, the sync, and the pages of the app itself, on two Macs with one bucket.
@MainActor
final class SharedMeetingsTests: XCTestCase {
    private var root: URL!
    private let bucket = FakeBucket()

    override func setUp() async throws {
        continueAfterFailure = false
        root = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-shared-\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    @MainActor private struct Mac {
        let library: MeetingLibrary
        let sync: R2SyncService
        func item(_ id: String) -> MeetingLibrary.Item? { library.items.first { $0.id == id } }
    }

    private func mac(_ name: String, isOn: Bool = true) throws -> Mac {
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
        return Mac(library: library, sync: sync)
    }

    @discardableResult
    private func record(on mac: Mac, title: String? = nil) throws -> String {
        let started = DesignSnapshots.start
        let (id, folder) = try mac.library.createFolder(startedAt: started)
        try Data(count: 5000).write(to: folder.appendingPathComponent(MeetingStore.micFileName))
        let record = MeetingRecord(id: id, state: .recording, startedAt: started, endedAt: started.addingTimeInterval(60), sampleRate: 48_000,
                                   devices: .init(mic: "Sample Mic", system: "Sample Output"), recordedBy: mac.library.mac.id)
        try MeetingStore.write(record, to: folder)
        try MeetingStore.write(Transcript(meetingId: id, pass: .final, model: "sample", language: "ja", segments: [
            TranscriptSegment(speaker: .other, start: 1, end: 2, text: "一つ目", name: "Ana"), TranscriptSegment(speaker: .other, start: 3, end: 4, text: "二つ目", name: "Ben"),
        ]), record: record, to: folder)
        mac.library.recordingEnded(record, live: nil, transcriber: .failure(.missingModel))
        if let title { mac.library.rename(try XCTUnwrap(mac.item(id)), to: title) }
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

    // MARK: - What a copy can do

    func testACopyIsShownWithTheMacThatRecordedItAndCannotBeChanged() async throws {
        let (a, b) = (try mac("aaaa"), try mac("bbbb"))
        let id = try record(on: a, title: "One")
        await sync(a, b)
        let copy = try XCTUnwrap(b.item(id))
        XCTAssertEqual(b.library.recorder(of: copy).label, "録音した Mac：Mac aaaa")
        XCTAssertNil(a.library.recorder(of: a.item(id)!).label)

        b.library.updateFolders { $0.create(named: "Folder", id: "F") }
        b.library.rename(copy, to: "Two")
        _ = b.library.renameSpeaker("Ana", to: "Cy", in: copy)
        b.library.move([id], to: "F")
        b.library.delete([copy])
        b.library.deleteAudio([copy])
        b.library.retranscribe(copy)
        XCTAssertEqual(b.item(id)?.record.title, "One")
        XCTAssertEqual(b.library.transcript(of: copy)?.speakerNames, ["Ana", "Ben"])
        XCTAssertNil(b.library.folders.folder(of: id))
        XCTAssertEqual(b.library.deletionBlock([copy]), "ほかの Mac で録音した会議は、その Mac で削除できます")
        XCTAssertNil(b.library.activity[id])
        XCTAssertEqual(b.library.messages[id]?.text, "音声があるのは、録音した Mac だけです。清書はその Mac でできます。")
        XCTAssertEqual(b.sync.queue.pendingUpserts, [])
        XCTAssertEqual(b.sync.queue.pendingDeletes, [])
        await sync(b, a)
        XCTAssertEqual(a.item(id)?.record.title, "One")
        XCTAssertEqual(a.library.folders.folders.map(\.name), ["Folder"])
    }

    func testACopyIsNotTakenForAMeetingOfThisMacWithoutItsAudio() async throws {
        let (a, b) = (try mac("aaaa"), try mac("bbbb"))
        let started = DesignSnapshots.start
        // Without a model there is only the audio.
        let (id, folder) = try a.library.createFolder(startedAt: started)
        try Data(count: 5000).write(to: folder.appendingPathComponent(MeetingStore.micFileName))
        a.library.recordingEnded(MeetingRecord(id: id, state: .recording, startedAt: started, endedAt: started, sampleRate: 48_000,
                                               devices: .init(mic: "Sample Mic", system: "Sample Output"), recordedBy: a.library.mac.id),
                                 live: nil, transcriber: .failure(.missingModel))
        let done = try record(on: a)
        await sync(a, b)
        while a.library.stage(of: a.item(id)!) == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(a.library.stage(of: a.item(id)!), .notTranscribed)
        XCTAssertNil(b.library.stage(of: try XCTUnwrap(b.item(id))), "nothing is left to do here")
        XCTAssertEqual(b.library.audioSize, 0)
        XCTAssertGreaterThan(a.library.audioSize, 0)
        let later = Date().addingTimeInterval(400 * 86_400)
        let (expiredOnB, expiredOnA) = (await b.library.expiredAudio(.month, now: later), await a.library.expiredAudio(.month, now: later))
        XCTAssertEqual(expiredOnB.map(\.id), [])
        XCTAssertEqual(expiredOnA.map(\.id), [done])
        // The next launch.
        b.library.markInterruptedMeetings()
        b.library.resumeFinalPasses()
        XCTAssertEqual(b.library.activity, [:])
        XCTAssertEqual(b.sync.queue.pendingUpserts, [])
    }

    func testDeletingAMeetingSaysThatItGoesEverywhereAndDoesSo() async throws {
        let (a, b, alone) = (try mac("aaaa"), try mac("bbbb"), try mac("cccc", isOn: false))
        let id = try record(on: a, title: "One")
        await sync(a, b)
        let deletion = Deletion(.meeting, of: [a.item(id)!], reach: a.library.deletionReach([a.item(id)!]))
        XCTAssertTrue(deletion.message.hasPrefix("「One」の録音と文字起こしを、同期しているすべての Mac から消します。\n元に戻せません。"), deletion.message)
        a.library.delete(deletion.items)
        await sync(a, b)
        XCTAssertEqual(b.library.items.map(\.id), [])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: b.library.root.path), [])

        let own = try record(on: alone, title: "Two")
        XCTAssertTrue(Deletion(.meeting, of: [alone.item(own)!], reach: alone.library.deletionReach([alone.item(own)!])).message.hasPrefix("「Two」の録音と文字起こしを消します。\n"))
    }

    func testWithoutSyncNothingIsSentOrKept() async throws {
        let a = try mac("aaaa", isOn: false)
        let id = try record(on: a, title: "One")
        await a.sync.flush()
        a.library.rename(a.item(id)!, to: "Two")
        XCTAssertEqual(bucket.calls, [:])
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("aaaa/\(SyncedMeetingFiles.directoryName)").path))
        XCTAssertNil(a.library.recorder(of: a.item(id)!).label)
        XCTAssertFalse(a.library.isReadOnly(a.item(id)!))
    }

    func testTheNameOfThisMacReachesTheOthers() async throws {
        let (a, b) = (try mac("aaaa"), try mac("bbbb"))
        let id = try record(on: a)
        await sync(a, b)
        a.sync.renameMac("  Studio\nDesk ")
        XCTAssertEqual(a.sync.macName, "Studio Desk")
        await sync(a, b)
        XCTAssertEqual(b.library.recorder(of: b.item(id)!).label, "録音した Mac：Studio Desk")
        a.sync.renameMac(nil)
        XCTAssertEqual(a.sync.macName, MacName.model)
    }

    // MARK: - An open page

    private final class KeyWindow: NSWindow { override var canBecomeKey: Bool { true } }

    private func page(_ mac: Mac, _ id: String?, editing: DetailRequest.Field? = nil) async throws -> NSWindow {
        let guide = SetupGuide(access: FakeSetupAccess(.done, .done, .done))
        let view = MainView(recorder: Recorder(library: mac.library), library: mac.library, guide: guide, selection: MeetingSelection(opened: id), editing: editing)
        let window = KeyWindow(contentRect: CGRect(x: -20000, y: -20000, width: 1000, height: 680), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.makeKeyAndOrderFront(nil)
        try await settle()
        return window
    }

    private func settle() async throws { try await Task.sleep(for: .milliseconds(400)) }

    private func picture(of window: NSWindow) throws -> Data {
        let view = try XCTUnwrap(window.contentView)
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return try XCTUnwrap(bitmap.tiffRepresentation)
    }

    private func field(in view: NSView?) -> NSTextField? {
        if let field = view as? NSTextField, field.isEditable { return field }
        return view?.subviews.lazy.compactMap { self.field(in: $0) }.first
    }

    /// What `mac` shows now looks like the same page opened anew.
    private func assertUpToDate(_ window: NSWindow, _ mac: Mac, _ id: String?, _ what: String) async throws {
        try await settle()
        let fresh = try await page(mac, id)
        defer { fresh.orderOut(nil) }
        XCTAssertEqual(try picture(of: window), try picture(of: fresh), what)
    }

    func testAnOpenMeetingShowsWhatAnotherMacChangedAndGoesWhenItIsDeleted() async throws {
        let (a, b) = (try mac("aaaa"), try mac("bbbb"))
        let id = try record(on: a, title: "One")
        await sync(a, b)
        let window = try await page(b, id)
        defer { window.orderOut(nil) }
        let before = try picture(of: window)
        _ = a.library.renameSpeaker("Ana", to: "Cy", in: a.item(id)!)
        a.library.rename(a.item(id)!, to: "Two")
        await sync(a, b)
        try await assertUpToDate(window, b, id, "the new names")
        XCTAssertNotEqual(try picture(of: window), before)
        a.library.delete([a.item(id)!])
        await sync(a, b)
        try await assertUpToDate(window, b, nil, "the list")
    }

    func testAChangeOfAnotherMacLeavesWhatIsBeingTypedAlone() async throws {
        let (a, b) = (try mac("aaaa"), try mac("bbbb"))
        let id = try record(on: a, title: "One")
        await sync(a, b)
        let window = try await page(a, id, editing: .title)
        defer { window.orderOut(nil) }
        // As a click does. macOS 15 often drops the focus that SwiftUI asks for.
        if !(window.firstResponder is NSTextView) { window.makeFirstResponder(field(in: window.contentView)) }
        try await settle()
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        editor.insertText(" and more", replacementRange: NSRange(location: NSNotFound, length: 0))
        // The other Mac names a person.
        b.sync.hooks.willChangeMeeting(id)
        try MeetingStore.renameSpeaker("Ana", to: "Cy", in: b.item(id)!.folder)
        b.sync.hooks.upsertMeeting(id)
        await sync(b, a)
        try await settle()
        XCTAssertEqual(a.library.transcript(of: a.item(id)!)?.speakerNames, ["Cy", "Ben"])
        XCTAssertTrue(window.firstResponder === editor, "still typing")
        XCTAssertEqual(editor.string, "One and more")
        window.makeFirstResponder(nil)
        try await settle()
        XCTAssertEqual(a.item(id)?.record.title, "One and more")
        try await assertUpToDate(window, a, id, "both changes")
        await sync(a, b)
        XCTAssertEqual(b.item(id)?.record.title, "One and more")
        XCTAssertEqual(b.library.transcript(of: b.item(id)!)?.speakerNames, ["Cy", "Ben"])
    }
}
