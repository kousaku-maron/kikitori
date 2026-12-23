import AppKit
import KikitoriR2
import SwiftUI
import XCTest
@testable import Kikitori
@testable import MeetingCore

/// Connecting a bucket from the settings, and what is told about a value in the wrong field.
@MainActor
final class R2SetupTests: XCTestCase {
    // In the forms that Cloudflare documents. Written out, they would look like leaked keys.
    private static let id = String(repeating: "0a", count: 16)
    private static let secret = String(repeating: "0b", count: 32)
    private static let tokens = ["cfut_", "cfat_"].map { $0 + String(repeating: "x", count: 48) }
    private static let r2 = "https://account.r2.cloudflarestorage.com"

    private var root: URL!
    private var defaults: UserDefaults!
    private var suite: String!
    private var bucket: LocalBucket!
    private let keys = InMemoryCredentials()

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-r2-setup-\(UUID().uuidString)")
        suite = "app.kikitori.r2-setup.\(UUID().uuidString)"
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

    /// As an earlier version left it.
    private func connect(isOn: Bool = true) throws -> R2SyncService {
        keys.values = [.accessKeyId: "old-id", .secretAccessKey: "old-secret"]
        let endpoint = try XCTUnwrap(R2ParsedEndpoint.parse(bucket.endpoint)).baseEndpoint
        R2SettingsStore.save(R2SettingsSnapshot(enabled: isOn, accountId: "", bucket: LocalBucket.name, endpoint: endpoint), to: defaults)
        return makeSync()
    }

    // MARK: - What was pasted

    func testAValueInTheWrongFieldIsNamed() {
        for token in Self.tokens {
            XCTAssertEqual(R2KeyDraft(accessKeyId: token).mistake(in: .accessKeyId), .tokenValue)
            XCTAssertEqual(R2KeyDraft(secretKey: token).mistake(in: .secretKey), .tokenValue)
        }
        let swapped = R2KeyDraft(accessKeyId: Self.secret, secretKey: Self.id, endpoint: Self.r2 + "/meetings")
        XCTAssertEqual(swapped.mistake(in: .accessKeyId), .secretAsID)
        XCTAssertEqual(swapped.mistake(in: .secretKey), .idAsSecret)
        XCTAssertEqual(swapped.firstToCorrect(hasStoredKey: false), .accessKeyId)
        XCTAssertEqual(R2KeyDraft(accessKeyId: Self.secret, endpoint: "https://dash.cloudflare.com/x").mistake(in: .accessKeyId), .secretAsID)
        XCTAssertEqual(R2KeyDraft(accessKeyId: "\(Self.id)\n\(Self.id)").mistake(in: .accessKeyId), .broken)
        for url in ["meetings", Self.id, "account.r2.cloudflarestorage.com/meetings", "https://dash.cloudflare.com/x", "https://pub-1.r2.dev", "https://pub-1.r2.dev/a"] {
            XCTAssertEqual(R2KeyDraft(endpoint: url).mistake(in: .endpoint), .notEndpoint, url)
        }
        for token in Self.tokens {
            for field in [R2KeyDraft.Field.accessKeyId, .secretKey] { XCTAssertFalse(R2KeyDraft.Mistake.tokenValue.text(in: field).contains(token)) }
        }
    }

    func testWhatIsNotSurelyWrongIsLeftToR2() {
        let good = R2KeyDraft(accessKeyId: Self.id, secretKey: Self.secret, endpoint: Self.r2 + "/meetings")
        XCTAssertNil(good.firstToCorrect(hasStoredKey: false))
        // Unknown forms, and the forms of R2 on a server that is not R2.
        for draft in [R2KeyDraft(accessKeyId: "short", secretKey: String(repeating: "x", count: 40), endpoint: Self.r2 + "/meetings"),
                      R2KeyDraft(accessKeyId: Self.secret, secretKey: Self.id, endpoint: "https://s3.example.com/meetings"),
                      R2KeyDraft(accessKeyId: Self.id, secretKey: Self.secret, endpoint: "https://account.eu.r2.cloudflarestorage.com/meetings/"),
                      R2KeyDraft(accessKeyId: " \(Self.id)\n", secretKey: "\t\(Self.secret) ", endpoint: " \(Self.r2)/meetings\n")] {
            XCTAssertNil(draft.firstToCorrect(hasStoredKey: false), draft.endpoint)
        }
    }

    func testTheBucketIsAskedForOnlyWhenTheURLHasNone() {
        XCTAssertFalse(R2KeyDraft().needsBucket)
        XCTAssertFalse(R2KeyDraft(endpoint: "https://dash.cloudflare.com").needsBucket)
        XCTAssertFalse(R2KeyDraft(endpoint: Self.r2 + "/meetings").needsBucket)
        var draft = R2KeyDraft(accessKeyId: Self.id, secretKey: Self.secret, endpoint: Self.r2)
        XCTAssertTrue(draft.needsBucket)
        XCTAssertEqual(draft.firstToCorrect(hasStoredKey: false), .bucket)
        draft.bucket = " "
        XCTAssertEqual(draft.firstToCorrect(hasStoredKey: false), .bucket)
        draft.bucket = "meetings"
        XCTAssertNil(draft.firstToCorrect(hasStoredKey: false))
        draft.bucket = "two words"
        XCTAssertEqual(draft.mistake(in: .bucket), .broken)
        draft.endpoint = Self.r2 + "/meetings"
        XCTAssertNil(draft.firstToCorrect(hasStoredKey: false), "a field that is gone keeps nothing back")
    }

    func testAStoredKeyStaysOnlyAsAWhole() {
        var draft = R2KeyDraft(endpoint: Self.r2 + "/meetings")
        XCTAssertNil(draft.firstToCorrect(hasStoredKey: true))
        XCTAssertEqual(draft.firstToCorrect(hasStoredKey: false), .accessKeyId)
        draft.accessKeyId = Self.id
        XCTAssertEqual(draft.firstToCorrect(hasStoredKey: true), .secretKey)
    }

    // MARK: - With the keyboard alone

    /// On the page a user sees, where the way back has the keyboard first. A form without a page starts
    /// on this button, and macOS 15 then takes Tab past it.
    func testCloudflareIsOpenedWithTheKeyboard() throws {
        let stage = try SettingsStage(in: root.appendingPathComponent("stage"))
        defer { stage.end() }
        var opened: [URL] = []
        stage.route.open(.sync)
        let window = show(stage.view(.init(sync: makeSync())).environment(\.openURL, OpenURLAction { opened.append($0); return .handled }))
        defer { window.orderOut(nil) }
        settle(0.35)
        let back = window.firstResponder
        press(.tab, in: window)
        // macOS 27 moves on with Tab only in an active app, which a test is not. On macOS 15 it does
        // move, inside the view of the whole window, which stays the first responder.
        if window.firstResponder === back, back !== window.contentView {
            window.selectNextKeyView(nil)
            settle()
        }
        press(.space, in: window)
        XCTAssertEqual(opened, [R2ConnectForm.cloudflarePage])
        XCTAssertEqual(stage.route.page, .sync)
    }

    func testABucketIsConnectedFromTopToBottomWithTheKeyboard() throws {
        let sync = makeSync()
        let window = show(R2SettingsSection(sync: sync))
        defer { window.orderOut(nil) }
        window.makeFirstResponder(fields(in: window).first)
        settle()
        try type("  \(Self.id)\n", in: window)
        press(.tab, in: window)
        try type(Self.secret, in: window)
        press(.tab, in: window)
        try type(bucket.server.url(""), in: window)
        // It leads to the field that the URL made necessary.
        press(.enter, in: window)
        XCTAssertTrue(bucket.server.requests.isEmpty)
        try type(LocalBucket.name, in: window)
        press(.enter, in: window)
        wait { sync.isConfigured && sync.connectionState == .connected }
        XCTAssertEqual(keys.values, [.accessKeyId: Self.id, .secretAccessKey: Self.secret])
        XCTAssertEqual(sync.settings.bucket, LocalBucket.name)
        XCTAssertFalse(sync.settings.enabled, "the switch stays the user's")
        wait { self.fields(in: window).isEmpty }
        XCTAssertEqual(fields(in: window).count, 0, "the fields fold away")
    }

    func testNothingIsSentWhileAValueIsInTheWrongField() throws {
        let sync = makeSync()
        let window = show(R2ConnectForm(sync: sync, draft: R2KeyDraft(accessKeyId: Self.id, secretKey: Self.tokens[0], endpoint: bucket.endpoint)))
        defer { window.orderOut(nil) }
        window.makeFirstResponder(fields(in: window).first)
        settle()
        press(.enter, in: window)
        XCTAssertTrue(bucket.server.requests.isEmpty)
        XCTAssertEqual(sync.connectionState, .idle)
        // The field to correct has the keyboard, with what is in it selected.
        try type(Self.secret, in: window)
        press(.enter, in: window)
        wait { sync.isConfigured }
        XCTAssertEqual(keys.values[.secretAccessKey], Self.secret)
    }

    // MARK: - Another key

    func testReplacingAKeyKeepsTheOldOneUntilTheNewOneWorks() throws {
        let sync = try connect(isOn: false)
        let before = sync.settings
        var ends = 0
        let window = show(R2ConnectForm(sync: sync, isReplacing: true) { ends += 1 })
        defer { window.orderOut(nil) }
        bucket.setRule { _, _ in .init(status: 403, body: Data("<Error><Code>AccessDenied</Code></Error>".utf8)) }
        // The first field has the keyboard, and the URL of the bucket is there.
        try type(Self.id, in: window)
        press(.enter, in: window)
        try type(Self.secret, in: window)
        press(.enter, in: window)
        wait { if case .failed = sync.connectionState { true } else { false } }
        XCTAssertEqual(keys.values, [.accessKeyId: "old-id", .secretAccessKey: "old-secret"])
        XCTAssertEqual(ends, 0)
        press(.escape, in: window)
        XCTAssertEqual(ends, 1)
        XCTAssertEqual(sync.connectionState, .idle, "the failed key is forgotten")
        XCTAssertEqual(sync.settings, before)

        bucket.setRule { $1() }
        press(.enter, in: window)
        wait { ends == 2 }
        XCTAssertEqual(keys.values, [.accessKeyId: Self.id, .secretAccessKey: Self.secret])
        XCTAssertEqual(sync.settings, before, "only the key changed")
    }

    func testOnlyARefusedKeyAsksForAnother() async throws {
        let sync = try connect()
        bucket.setRule { _, _ in .init(status: 503) }
        await sync.flush()
        XCTAssertNotNil(sync.lastError)
        XCTAssertFalse(sync.needsAnotherKey)
        bucket.setRule { _, _ in .init(status: 403, body: Data("<Error><Code>RequestTimeTooSkewed</Code></Error>".utf8)) }
        await sync.flush()
        XCTAssertFalse(sync.needsAnotherKey, "another key does not set the clock")
        bucket.setRule { _, _ in .init(status: 403, body: Data("<Error><Code>AccessDenied</Code></Error>".utf8)) }
        await sync.flush()
        XCTAssertTrue(sync.needsAnotherKey)
        bucket.setRule { $1() }
        await sync.flush()
        XCTAssertNil(sync.lastError)
        XCTAssertFalse(sync.needsAnotherKey)
    }

    // MARK: - What stays

    func testAConnectionOfAnEarlierVersionIsShownAsItWas() throws {
        let sync = try connect()
        let before = (sync.settings, sync.queue, keys.values)
        let window = show(R2SettingsSection(sync: sync))
        defer { window.orderOut(nil) }
        XCTAssertEqual(fields(in: window).count, 0)
        XCTAssertEqual(sync.settings, before.0)
        XCTAssertEqual(sync.queue, before.1)
        XCTAssertEqual(keys.values, before.2)
        XCTAssertEqual(makeSync().settings, before.0)
        XCTAssertTrue(bucket.server.requests.isEmpty)
    }

    func testDisconnectingLeavesTheMeetingsHereAndInTheBucket() async throws {
        let id = "20261220-100000"
        let folder = root.appendingPathComponent("meetings/\(id)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try MeetingStore.write(MeetingRecord(id: id, state: .done, startedAt: Date(timeIntervalSince1970: 1_797_700_000), endedAt: Date(timeIntervalSince1970: 1_797_701_000),
                                             sampleRate: 48_000, devices: .init(mic: "Mic", system: "System")), to: folder)
        let sync = try connect()
        await sync.flush()
        let stored = bucket.keys
        XCTAssertTrue(stored.contains("meetings/\(id)/meeting.json"))

        sync.deleteCredentials()
        await sync.flush()
        XCTAssertEqual(keys.values, [:])
        XCTAssertFalse(sync.isConfigured)
        XCTAssertFalse(sync.settings.enabled)
        XCTAssertEqual(bucket.keys, stored)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("meeting.json").path))
    }

    // MARK: - A window with keys

    /// SwiftUI moves focus only in the key window, which an offscreen window of an inactive test never is.
    private final class KeyWindow: NSWindow {
        override var isKeyWindow: Bool { true }
    }

    private enum Key: UInt16 { case space = 49, enter = 36, tab = 48, escape = 53 }

    private func show(_ view: some View) -> NSWindow {
        let window = KeyWindow(contentRect: CGRect(x: -20000, y: -20000, width: 580, height: 800), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.makeKeyAndOrderFront(nil)
        settle(0.3)
        return window
    }

    private func press(_ key: Key, in window: NSWindow) {
        let characters = switch key { case .space: " "; case .enter: "\r"; case .tab: "\t"; case .escape: "\u{1B}" }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            NSApp.sendEvent(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: window.windowNumber, context: nil, characters: characters,
                                             charactersIgnoringModifiers: characters, isARepeat: false, keyCode: key.rawValue)!)
        }
        settle()
    }

    /// Into the field that has the keyboard, as a paste.
    private func type(_ text: String, in window: NSWindow) throws {
        // The first text field of a process gets its cursor late on a slow machine.
        for _ in 0..<50 where !(window.firstResponder is NSTextView) { settle(0.1) }
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        editor.insertText(text, replacementRange: editor.selectedRange())
        settle()
    }

    private func fields(in window: NSWindow) -> [NSTextField] {
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        return all(window.contentView!).compactMap { $0 as? NSTextField }.filter(\.isEditable)
    }

    private func settle(_ seconds: TimeInterval = 0.15) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    private func wait(for condition: () -> Bool) {
        for _ in 0..<250 where !condition() { settle(0.02) }
    }
}
