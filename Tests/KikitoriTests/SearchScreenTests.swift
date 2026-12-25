import AppKit
import SwiftUI
import XCTest
@testable import Kikitori
@testable import MeetingCore

/// Searches made-up meetings in the main window, offscreen, with real key events.
/// `KIKITORI_SNAPSHOT_DIR=/tmp/kikitori-snapshots swift test --filter SearchScreenTests` also keeps pictures of it.
@MainActor
final class SearchScreenTests: XCTestCase {
    /// SwiftUI moves focus only in the key window, which an offscreen window of an inactive test never is.
    private final class KeyWindow: NSWindow {
        override var isKeyWindow: Bool { isVisible }
    }

    private enum Key: UInt16 { case up = 126, down = 125, space = 49, enter = 36, escape = 53, f = 3 }

    private var root = URL(fileURLWithPath: "/")
    private var windows: [NSWindow] = []

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-search-screen-\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        for window in windows { window.orderOut(nil) }
        windows = []
        try? FileManager.default.removeItem(at: root)
    }

    private func show(_ library: MeetingLibrary, _ search: MeetingSearch, dark: Bool = false, size: TextSize = .medium,
                      selection: MeetingSelection = MeetingSelection()) -> NSWindow {
        let window = KeyWindow(contentRect: CGRect(x: -20000, y: -20000, width: 1000, height: 680),
                               styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let view = MainView(recorder: Recorder(library: library), library: library, guide: SetupGuide(access: FakeSetupAccess(.done, .done, .done)),
                            selection: selection, search: search)
        let host = NSHostingView(rootView: view.japaneseTypesetting().background(Theme.page).environment(\.previewToday, DesignSnapshots.start)
            .environment(\.textSize, size))
        host.sizingOptions = []
        host.sceneBridgingOptions = .toolbars
        window.toolbarStyle = .unified
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        leaveKeyboardNavigation()
        windows.append(window)
        settle(0.35)
        return window
    }

    /// 清書 of a long talk, with `word` said once, far down.
    private func writeLongTalk(_ word: String, in item: MeetingLibrary.Item) throws {
        let segments = (0..<400).map { line in
            let text = line == 250 ? "それでは、\(word)の話に移ります。" : String(repeating: "この行は長さを変えるための文です。", count: line * 7 % 5 + 1)
            return TranscriptSegment(speaker: line % 2 == 0 ? .me : .other, start: Double(line) * 10, end: Double(line) * 10 + 6, text: text)
        }
        try MeetingStore.write(Transcript(meetingId: item.id, pass: .final, model: "sample", language: "ja", segments: segments), record: item.record, to: item.folder)
    }

    func testAWordIsFoundOpenedAndLeftFromTheKeyboardAlone() throws {
        let (library, ids) = try DesignSnapshots.sampleLibrary(in: root)
        let long = try XCTUnwrap(library.items.first { $0.id == ids[2] })
        try writeLongTalk("駐輪場", in: long)
        let search = MeetingSearch(library: library)
        let folder = MeetingScope.folder(library.folders.folders[0].id)
        let window = show(library, search, selection: MeetingSelection(scope: folder, meetings: [ids[3]]))
        let list = try picture(of: window)

        press(.f, in: window, modifiers: .command)
        settle(0.35)
        XCTAssertTrue(window.firstResponder is NSTextView, "the search has the cursor")
        keep(window, "search-open")
        convert("ちゅう", in: window)
        XCTAssertEqual(search.text, "", "a word is looked for once it is confirmed")
        type("駐輪場　話", in: window)
        wait { search.found?.query == SearchQuery("駐輪場　話") }
        XCTAssertEqual(search.found?.results.map(\.meeting.id), [ids[2]], "in all folders")
        XCTAssertEqual(search.found?.rows.count, 2)

        press(.down, in: window)
        press(.down, in: window)
        XCTAssertEqual(search.selected, search.found?.rows[1])
        press(.enter, in: window)
        settle(0.6)
        XCTAssertEqual(search.place(in: ids[2]), "me-2500.0")
        keep(window, "search-opened")
        // Only the marks of two lines change with an arrow key, and they are in the middle of the page. If
        // the line were not on the screen, or had no mark, all of the page would move, or nothing.
        let opened = try bitmap(of: window)
        press(.down, in: window)
        settle(0.6)
        let changed = try XCTUnwrap(rowsThatDiffer(opened, try bitmap(of: window)), "the arrow keys go on from the line")
        XCTAssertGreaterThan(changed.lowerBound, 200, "\(changed)")
        XCTAssertLessThan(changed.upperBound, 580, "\(changed)")

        press(.escape, in: window)
        settle(0.35)
        XCTAssertTrue(search.isOpen, "back at the results")
        XCTAssertNotNil(search.found)
        XCTAssertEqual(search.selected, search.found?.rows[1])
        XCTAssertTrue(window.firstResponder is NSTextView)
        press(.escape, in: window)
        settle(0.6)
        XCTAssertFalse(search.isOpen)
        XCTAssertNotEqual(list, try picture(of: window), "the list has the keyboard, and shows where")
        leaveKeyboardNavigation()
        XCTAssertEqual(list, try picture(of: window), "the list, its folder, and what was selected in it are as before")
    }

    func testReturnOpensTheFirstLineAndEscapeLeavesAWordAlone() throws {
        let (library, ids) = try DesignSnapshots.sampleLibrary(in: root)
        let search = MeetingSearch(library: library)
        let window = show(library, search)
        press(.f, in: window, modifiers: .command)
        settle(0.35)
        type("展示会", in: window)
        wait { search.found != nil }
        press(.space, in: window)
        XCTAssertEqual(search.found?.results.map(\.meeting.id), [ids[4]])
        press(.enter, in: window)
        settle(0.35)
        XCTAssertEqual(search.place(in: ids[4]), "me-0.0")
        press(.escape, in: window)
        settle(0.35)
        press(.escape, in: window)
        settle(0.35)
        XCTAssertFalse(search.isOpen)
        XCTAssertNil(search.found)
    }

    func testTheResultsFollowTheLibrary() throws {
        let (library, ids) = try DesignSnapshots.sampleLibrary(in: root)
        let search = MeetingSearch(library: library)
        search.open()
        func look(_ text: String, finds expected: [String], _ what: String, line: UInt = #line) {
            search.text = text
            wait { search.found.map { $0.query == SearchQuery(text) && $0.results.map(\.meeting.id) == expected } ?? false }
            XCTAssertEqual(search.found?.results.map(\.meeting.id), expected, what, line: line)
        }
        func item(_ index: Int) -> MeetingLibrary.Item { library.items.first { $0.id == ids[index] }! }
        look("リリース準備", finds: [ids[0]], "a title")
        library.rename(item(1), to: "リリース準備の続き")
        look("リリース準備", finds: [ids[0], ids[1]], "a new title, while the results are up")
        _ = library.renameSpeaker("Tanaka Ken", to: "緑川", in: item(0))
        look("緑川", finds: [ids[0]], "a new name")
        try writeLongTalk("駐輪場", in: item(1))
        library.meetingsChanged([ids[1]])
        look("駐輪場", finds: [ids[1]], "what another Mac changed")
        library.delete([item(1)])
        look("駐輪場", finds: [], "a deleted meeting")

        // The same while the search is closed, so nothing of a deleted meeting stays in memory.
        _ = search.close()
        library.delete([item(0)])
        search.open()
        look("リリース準備", finds: [], "deleted while closed")
    }

    func testManyLinesOfAMeetingAreShownWhenAsked() throws {
        let (library, ids) = try DesignSnapshots.sampleLibrary(in: root)
        let item = try XCTUnwrap(library.items.first { $0.id == ids[2] })
        try writeLongTalk("駐輪場", in: item)
        let search = MeetingSearch(library: library)
        var selection = MeetingSelection()
        search.open()
        search.text = "長さを変える"
        wait { search.found != nil }
        XCTAssertEqual(search.found?.rows.count, 1 + MeetingSearch.shownLines + 1)
        search.choose(.more(ids[2]), in: &selection)
        XCTAssertEqual(search.found?.rows.count, 1 + 399)
        XCTAssertNil(selection.opened)
        XCTAssertEqual(search.selected, search.found?.rows[1 + MeetingSearch.shownLines])
    }

    func testPictures() throws {
        guard ProcessInfo.processInfo.environment["KIKITORI_SNAPSHOT_DIR"] != nil else { throw XCTSkip("set KIKITORI_SNAPSHOT_DIR to render the screens") }
        let (library, ids) = try DesignSnapshots.sampleLibrary(in: root)
        try writeLongTalk("駐輪場", in: library.items.first { $0.id == ids[2] }!)
        for (name, text, dark, size) in [("search-list-light", "", false, TextSize.medium), ("search-results-light", "案内", false, .medium), ("search-results-dark", "案内", true, .medium),
                                         ("search-title-light", "りりーす 確認", false, .medium), ("search-many-dark", "長さを変える", true, .medium),
                                         ("search-name-light", "佐藤", false, .medium), ("search-none-light", "ひつじ雲", false, .medium),
                                         ("search-none-dark", "ひつじ雲", true, .medium), ("search-large-light", "案内", false, .large)] {
            let search = MeetingSearch(library: library)
            let window = show(library, search, dark: dark, size: size)
            search.open()
            search.text = text
            if !text.isEmpty { wait { search.found != nil } }
            settle(0.35)
            if name.contains("dark") { search.step(1); search.step(1); settle() }
            keep(window, name)
        }
        for dark in [false, true] {
            let search = MeetingSearch(library: library)
            let window = show(library, search, dark: dark)
            press(.f, in: window, modifiers: .command)
            settle(0.35)
            type("駐輪場", in: window)
            wait { search.found != nil }
            press(.enter, in: window)
            settle(0.8)
            keep(window, dark ? "search-opened-dark" : "search-opened-light")
        }
    }

    // MARK: keys

    /// A click, which takes the mark of the keyboard away.
    private func leaveKeyboardNavigation() {
        NSApp.sendEvent(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                           context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
        settle()
    }

    private func keep(_ window: NSWindow, _ name: String) {
        guard let path = ProcessInfo.processInfo.environment["KIKITORI_SNAPSHOT_DIR"], let host = window.contentView?.superview,
              let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path).appendingPathComponent(name + ".png"))
    }

    private func picture(of window: NSWindow) throws -> Data { try XCTUnwrap(bitmap(of: window).tiffRepresentation) }

    private func bitmap(of window: NSWindow) throws -> NSBitmapImageRep {
        let view = try XCTUnwrap(window.contentView)
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap
    }

    /// From the top, in points, and without the scroll bar, which comes and goes.
    private func rowsThatDiffer(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep) -> ClosedRange<Int>? {
        let scale = a.pixelsHigh / Int(a.size.height)
        let rows = stride(from: 0, to: a.pixelsHigh, by: scale).filter { y in
            stride(from: 0, to: a.pixelsWide - 20 * scale, by: scale).contains { a.colorAt(x: $0, y: y) != b.colorAt(x: $0, y: y) }
        }
        guard let first = rows.first, let last = rows.last else { return nil }
        return first / scale...last / scale
    }

    private func type(_ text: String, in window: NSWindow) {
        (window.firstResponder as? NSTextView)?.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        settle()
    }

    /// The letters an input method underlines until they are confirmed.
    private func convert(_ letters: String, in window: NSWindow) {
        (window.firstResponder as? NSTextView)?.setMarkedText(letters, selectedRange: NSRange(location: letters.utf16.count, length: 0),
                                                              replacementRange: NSRange(location: NSNotFound, length: 0))
        settle()
    }

    private func press(_ key: Key, in window: NSWindow, modifiers: NSEvent.ModifierFlags = []) {
        let characters = switch key {
        case .up: "\u{F700}"
        case .down: "\u{F701}"
        case .space: " "
        case .enter: "\r"
        case .escape: "\u{1B}"
        case .f: "f"
        }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            NSApp.sendEvent(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: window.windowNumber, context: nil, characters: characters,
                                             charactersIgnoringModifiers: characters, isARepeat: false, keyCode: key.rawValue)!)
        }
        settle()
    }

    private func settle(_ seconds: TimeInterval = 0.15) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    private func wait(_ isDone: () -> Bool) {
        let deadline = Date().addingTimeInterval(10)
        while !isDone(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        settle()
    }
}
