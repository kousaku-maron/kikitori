import AppKit
import SwiftUI
import XCTest
@testable import Kikitori
@testable import MeetingCore

/// Sends real key events to the main window, offscreen. Nothing records: 録音開始 is counted instead.
@MainActor
final class KeyboardTests: XCTestCase {
    private final class State: ObservableObject {
        @Published var selection = MeetingSelection()
        var recordings = 0
    }

    private struct Host: View {
        @ObservedObject var state: State
        let library: MeetingLibrary

        var body: some View {
            MeetingListView(library: library, selection: $state.selection, record: { state.recordings += 1 })
        }
    }

    /// SwiftUI moves focus only in the key window, which an offscreen window of an inactive test never is.
    private final class KeyWindow: NSWindow {
        override var isKeyWindow: Bool { isVisible }
    }

    private enum Key: UInt16 { case up = 126, down = 125, left = 123, right = 124, space = 49, enter = 36, tab = 48, escape = 53, delete = 51 }

    func testTheListWorksFromTheKeyboardAlone() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-keys-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let (library, _) = try DesignSnapshots.sampleLibrary(in: root)
        let state = State()
        let window = show(Host(state: state, library: library))
        defer { window.orderOut(nil) }
        let order = library.items.map(\.id)

        press(.down, in: window)
        XCTAssertEqual(state.selection.single, order[0])
        XCTAssertNil(state.selection.opened, "moving through the list opens nothing")
        press(.down, in: window)
        press(.down, in: window, modifiers: .shift)
        XCTAssertEqual(state.selection.meetings, [order[1], order[2]])
        press(.down, in: window)
        press(.enter, in: window)
        XCTAssertEqual(state.selection.opened, order[3])
        state.selection.close()
        settle()
        press(.right, in: window)
        XCTAssertEqual(state.selection.scope, .unfiled)
        press(.right, in: window)
        XCTAssertEqual(state.selection.scope, .folder(library.folders.folders[0].id))
        press(.down, in: window)
        XCTAssertNotNil(state.selection.single)
        // Up from the first meeting to the folders, where Return renames.
        press(.up, in: window)
        press(.enter, in: window)
        XCTAssertTrue(window.firstResponder is NSTextView, "the folder's name is being typed")
        press(.space, in: window)
        XCTAssertEqual(state.recordings, 0, "a space in a name must not start a recording")
        press(.escape, in: window)
        press(.space, in: window)
        XCTAssertEqual(state.recordings, 1)
    }

    func testCommandDeleteIsForMeetingsExceptOnAFolderOrInAName() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-keys-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let (library, _) = try DesignSnapshots.sampleLibrary(in: root)
        let state = State()
        var claimed = false
        let window = show(Host(state: state, library: library)
            .onPreferenceChange(DeleteKeyClaim.self) { value in MainActor.assumeIsolated { claimed = value } })
        defer { window.orderOut(nil) }
        press(.right, in: window)
        press(.right, in: window)
        press(.down, in: window)
        XCTAssertNotNil(state.selection.single)
        XCTAssertFalse(claimed, "a meeting in a folder")
        press(.up, in: window)
        XCTAssertTrue(claimed, "the folder itself, while the meeting is still selected")
        press(.enter, in: window)
        XCTAssertTrue(claimed, "the folder's name is being typed")
        // The first text field of a process gets its cursor, and gives it back, late on a slow machine.
        let deadline = Date().addingTimeInterval(5)
        while !(window.firstResponder is NSTextView), Date() < deadline { settle() }
        settle(0.5)
        press(.escape, in: window)
        settle(0.5)
        press(.left, in: window)
        XCTAssertFalse(claimed, "未分類 cannot be deleted; focus: \(String(describing: window.firstResponder))")
    }

    func testCommandDeleteOnAFolderAsksAboutTheFolder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-keys-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let (library, _) = try DesignSnapshots.sampleLibrary(in: root)
        let window = show(Host(state: State(), library: library))
        defer { window.orderOut(nil) }
        press(.right, in: window)
        press(.right, in: window)
        press(.down, in: window)
        press(.up, in: window)
        press(.delete, in: window, modifiers: .command)
        XCTAssertNotNil(window.attachedSheet)
        window.attachedSheet.map(window.endSheet)
    }

    func testEscapeGoesBackFromAMeetingButOnlyPutsBackANameBeingTyped() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-keys-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let (library, _) = try DesignSnapshots.sampleLibrary(in: root)
        var closed = 0
        func detail(_ request: DetailRequest?) -> AnyView {
            AnyView(MeetingDetailView(item: library.items[0], library: library, request: request) { closed += 1 })
        }
        let window = show(detail(nil))
        defer { window.orderOut(nil) }
        (window.contentView as? NSHostingView<AnyView>)?.rootView = detail(DetailRequest(field: .title))
        settle()
        XCTAssertTrue(window.firstResponder is NSTextView, "the title is being typed")
        press(.escape, in: window)
        XCTAssertEqual(closed, 0)
        press(.escape, in: window)
        XCTAssertEqual(closed, 1)
    }

    func testTheSpaceBarStopsARecordingOnlyOnItsOwnPage() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-keys-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let (library, ids) = try DesignSnapshots.sampleLibrary(in: root)
        let guide = SetupGuide(access: FakeSetupAccess(.done, .done, .done))
        let recorder = DesignSnapshots.recording(in: library)
        let id = try XCTUnwrap(recorder.recording?.id)
        func open(_ meeting: String?) -> NSWindow {
            show(MainView(recorder: recorder, library: library, guide: guide, selection: MeetingSelection(opened: meeting)))
        }
        for elsewhere in [nil, ids[0]] {
            let window = open(elsewhere)
            defer { window.orderOut(nil) }
            press(.space, in: window)
            XCTAssertEqual(recorder.recording?.id, id, "reading something else must not end the recording")
        }
        let window = open(id)
        defer { window.orderOut(nil) }
        press(.escape, in: window)
        press(.space, in: window)
        XCTAssertNotNil(recorder.recording, "Esc went back to the list")
        // The recording is still the selected row.
        press(.enter, in: window)
        press(.space, in: window)
        XCTAssertNil(recorder.recording)
    }

    /// On macOS 15 the list did not get the keyboard back from a page that asks for none.
    func testTheListTakesTheKeyboardBackFromEveryPage() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-keys-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let (library, ids) = try DesignSnapshots.sampleLibrary(in: root)
        try FileManager.default.removeItem(at: root.appendingPathComponent("meetings/\(ids[1])/transcript.json"))
        for page in ["the recording", "a meeting", "a meeting without text"] {
            let recorder = DesignSnapshots.recording(in: library)
            let recording = try XCTUnwrap(recorder.recording?.id)
            let window = show(MainView(recorder: recorder, library: library, guide: SetupGuide(access: FakeSetupAccess(.done, .done, .done))))
            defer { window.orderOut(nil) }
            let order = library.items.map(\.id)
            let row = try XCTUnwrap(order.firstIndex(of: page == "the recording" ? recording : page == "a meeting" ? ids[0] : ids[1]))
            for _ in 0...row { press(.down, in: window) }
            press(.enter, in: window)
            settle(0.35)
            press(.escape, in: window)
            settle(0.35)
            // Only from the list do these keys lead to the recording, where the space bar stops it.
            for _ in 0..<row { press(.up, in: window) }
            press(.enter, in: window)
            press(.space, in: window)
            XCTAssertNil(recorder.recording, "back from \(page)")
            if recorder.recording != nil { recorder.stop() }
            settle()
        }
    }

    func testTheTranscriptTakesTheKeyboardWhenTheRecordingStops() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-keys-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let (library, ids) = try DesignSnapshots.sampleLibrary(in: root)
        let recorder = DesignSnapshots.recording(in: library)
        let recording = try XCTUnwrap(recorder.recording?.id)
        let window = show(MainView(recorder: recorder, library: library, guide: SetupGuide(access: FakeSetupAccess(.done, .done, .done))))
        defer { window.orderOut(nil) }
        let row = try XCTUnwrap(library.items.firstIndex { $0.id == recording })
        for _ in 0...row { press(.down, in: window) }
        press(.enter, in: window)
        settle(0.35)
        try FileManager.default.copyItem(at: root.appendingPathComponent("meetings/\(ids[0])/transcript.json"),
                                         to: root.appendingPathComponent("meetings/\(recording)/transcript.json"))
        press(.space, in: window)
        XCTAssertNil(recorder.recording)
        settle(0.5)
        let before = try picture(of: window)
        XCTAssertEqual(before, try picture(of: window), "the page is at rest")
        press(.down, in: window)
        XCTAssertNotEqual(before, try picture(of: window), "an arrow key marks a line")
    }

    func testReturnPlaysTheChosenBubbleAndLeavingThePageStopsIt() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-keys-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try VoicePlayerTests.libraryWithAudio(in: root)
        let recorder = Recorder(library: library) { _ in throw CocoaError(.featureUnsupported) }
        let output = SilentOutput()
        func open(_ index: Int) -> NSWindow {
            show(MainView(recorder: recorder, library: library, guide: SetupGuide(access: FakeSetupAccess(.done, .done, .done)),
                          selection: MeetingSelection(opened: library.items[index].id), player: VoicePlayer(recorder: recorder, library: library, output: output)))
        }
        let window = open(0)
        press(.enter, in: window)
        XCTAssertNil(output.last, "no bubble is chosen")
        press(.down, in: window)
        press(.enter, in: window)
        XCTAssertEqual(output.last, "system.caf 11.5-18.3")
        press(.enter, in: window)
        XCTAssertFalse(output.isPlaying)
        press(.down, in: window)
        press(.enter, in: window)
        XCTAssertEqual(output.last, "mic.aec.caf 19.0-32.5")
        press(.escape, in: window)
        XCTAssertFalse(output.isPlaying, "back to the list")
        window.close()

        let closing = open(0)
        press(.down, in: closing)
        press(.enter, in: closing)
        XCTAssertTrue(output.isPlaying)
        closing.close()
        XCTAssertFalse(output.isPlaying, "the window closed")

        let silent = open(1)
        defer { silent.close() }
        press(.down, in: silent)
        press(.enter, in: silent)
        XCTAssertEqual(output.clips.count, 3, "a meeting without audio plays nothing")
    }

    func testTheButtonBesideABubblePlaysFromTheLineUnderThePointer() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-keys-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try VoicePlayerTests.libraryWithAudio(in: root)
        let output = SilentOutput()
        let sound = try XCTUnwrap(MeetingSound(of: library.items[0], player: VoicePlayer(recorder: Recorder(library: library), library: library, output: output)))
        // One bubble of mine on the right with two lines of the same length, on two rows each.
        let half = String(repeating: "あ", count: 40)
        let segments = [(1.0, half), (9.0, half)].map { TranscriptSegment(speaker: .me, start: $0.0, end: $0.0 + 7, text: $0.1) }
        let window = show(TranscriptList(segments: segments, sound: sound) { Color.clear.frame(height: 100) })
        defer { window.close() }
        let page = try XCTUnwrap(window.contentView)
        func location(_ x: CGFloat, _ y: CGFloat) -> CGPoint { page.convert(CGPoint(x: x, y: page.isFlipped ? y : page.bounds.height - y), to: nil) }
        /// Moves the pointer to a point from the top left of the page.
        func point(_ x: CGFloat, _ y: CGFloat) {
            page.mouseMoved(with: NSEvent.mouseEvent(with: .mouseMoved, location: location(x, y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                     windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!)
            settle()
        }
        let quiet = try picture(of: window)
        // SwiftUI follows the pointer only once it has come into this area, over something that wants it.
        let area = Int(bitPattern: Unmanaged.passUnretained(try XCTUnwrap(page.trackingAreas.first)).toOpaque())
        page.mouseEntered(with: NSEvent.enterExitEvent(with: .mouseEntered, location: location(400, 211), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                       windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: area, userData: nil)!)
        settle()
        XCTAssertNotEqual(quiet, try picture(of: window), "the button is there")
        point(400, 20)
        XCTAssertEqual(quiet, try picture(of: window), "and gone again")
        // The third row begins with the second line.
        point(400, 211)
        point(226, 211)
        click(CGPoint(x: 226, y: 211), in: window)
        settle()
        XCTAssertEqual(output.last, "mic.aec.caf 8.5-16.3")
        XCTAssertTrue(output.isPlaying)
        // It stays while it plays, wherever the pointer is.
        point(400, 20)
        XCTAssertNotEqual(quiet, try picture(of: window))
        point(226, 211)
        click(CGPoint(x: 226, y: 211), in: window)
        settle()
        XCTAssertFalse(output.isPlaying)
        point(400, 186)
        point(226, 161)
        click(CGPoint(x: 226, y: 161), in: window)
        settle()
        XCTAssertEqual(output.last, "mic.aec.caf 0.5-16.3")
    }

    /// Every kind of name, from every kind of way in: the menus, a click, and the keyboard. On macOS 15
    /// the field came up without the keyboard, and afterwards the arrow keys did nothing.
    func testEveryNameIsTypedOverAndThenThePageHasTheKeyboardAgain() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-keys-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let (library, ids) = try DesignSnapshots.sampleLibrary(in: root)
        let recorder = DesignSnapshots.recording(in: library)
        let recording = try XCTUnwrap(recorder.recording?.id)
        let menuBar = MenuBar()
        let window = show(WithMenuBar(menuBar: menuBar, content: MainView(recorder: recorder, library: library, guide: SetupGuide(access: FakeSetupAccess(.done, .done, .done)))))
        defer { window.orderOut(nil) }
        func title(_ id: String) -> String? { library.items.first { $0.id == id }?.record.title }
        func arrowMarksALine(_ after: String) throws {
            let before = try picture(of: window)
            press(.down, in: window)
            XCTAssertNotEqual(before, try picture(of: window), "the arrow keys after \(after)")
        }

        XCTAssertEqual(library.items.map(\.id).prefix(2), [recording, ids[0]])
        press(.down, in: window)
        press(.down, in: window)
        menuBar.menu?.edit(.title)
        settle(0.35)
        type("メニュー", in: window)
        press(.enter, in: window)
        XCTAssertEqual(title(ids[0])?.hasSuffix("メニュー"), true, "from the list, by the menu")
        try arrowMarksALine("the menu")

        let named = title(ids[0])
        clickUntilTyping(in: window, along: stride(from: 20, to: 90, by: 8).map { CGPoint(x: 60, y: $0) })
        type("クリック", in: window)
        press(.escape, in: window)
        XCTAssertNil(field(in: window.contentView), "Esc ends the typing")
        XCTAssertEqual(title(ids[0]), named)
        try arrowMarksALine("a click on the title")

        clickUntilTyping(in: window, along: stride(from: 250, to: 570, by: 14).map { CGPoint(x: $0, y: 66) })
        type("話者", in: window)
        press(.enter, in: window)
        let item = try XCTUnwrap(library.items.first { $0.id == ids[0] })
        XCTAssertTrue(Transcript.names(of: library.transcript(of: item), inCall: []).contains { $0.hasSuffix("話者") })
        try arrowMarksALine("a click on a speaker")

        press(.escape, in: window)
        settle(0.35)
        press(.up, in: window)
        press(.up, in: window)
        press(.right, in: window)
        press(.right, in: window)
        press(.enter, in: window)
        settle(0.35)
        type("フォルダ", in: window)
        press(.enter, in: window)
        XCTAssertTrue(library.folders.folders[0].name.hasSuffix("フォルダ"))
        press(.left, in: window)
        press(.left, in: window)
        press(.down, in: window)
        press(.enter, in: window)
        settle(0.35)

        clickUntilTyping(in: window, along: stride(from: 20, to: 90, by: 8).map { CGPoint(x: 60, y: $0) })
        type("録音", in: window)
        press(.enter, in: window)
        XCTAssertEqual(title(recording)?.hasSuffix("録音"), true, "on the page of the recording")
        press(.space, in: window)
        XCTAssertNil(recorder.recording)
    }

    func testTheNameBeingTypedIsSavedWhenAnotherIsStarted() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-keys-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let (library, ids) = try DesignSnapshots.sampleLibrary(in: root)
        let recorder = Recorder(library: library) { _ in fatalError("nothing records") }
        let window = show(MainView(recorder: recorder, library: library, guide: SetupGuide(access: FakeSetupAccess(.done, .done, .done))))
        defer { window.orderOut(nil) }
        let folders = library.folders.folders.map(\.name)
        press(.right, in: window)
        press(.right, in: window)
        press(.up, in: window)
        press(.enter, in: window)
        settle(0.35)
        type("一", in: window)
        // From the right, so that the first thing under the mouse is the ＋ after the last folder.
        for x in stride(from: 570, to: 200, by: -14) where library.folders.folders.count == folders.count { click(CGPoint(x: Double(x), y: 78), in: window) }
        settle(0.35)
        type("二", in: window)
        press(.enter, in: window)
        XCTAssertEqual(library.folders.folders.map(\.name), ["一", folders[1], "二"])

        press(.left, in: window)
        press(.left, in: window)
        press(.left, in: window)
        press(.left, in: window)
        press(.down, in: window)
        press(.enter, in: window)
        settle(0.35)
        clickUntilTyping(in: window, along: stride(from: 20, to: 90, by: 8).map { CGPoint(x: 60, y: $0) })
        type("三", in: window)
        func title() -> String { library.items.first { $0.id == ids[0] }?.record.title ?? "" }
        for x in stride(from: 250, to: 570, by: 14) where !title().hasSuffix("三") { click(CGPoint(x: Double(x), y: 66), in: window) }
        settle(0.35)
        XCTAssertTrue(title().hasSuffix("三"))
        type("四", in: window)
        press(.enter, in: window)
        let item = try XCTUnwrap(library.items.first { $0.id == ids[0] })
        XCTAssertTrue(Transcript.names(of: library.transcript(of: item), inCall: []).contains { $0.hasSuffix("四") })
    }

    func testSpacePressesTheFocusedButtonAndClaimsTheKey() {
        var presses = 0
        var claimed = false
        let window = show(Button("保存") { presses += 1 }.buttonStyle(SurfaceButtonStyle())
            .onPreferenceChange(SpaceKeyClaim.self) { value in MainActor.assumeIsolated { claimed = value } })
        defer { window.orderOut(nil) }
        XCTAssertFalse(claimed)
        press(.tab, in: window)
        XCTAssertTrue(claimed, "a focused button must keep the space bar from starting a recording")
        press(.space, in: window)
        XCTAssertEqual(presses, 1)
        press(.enter, in: window)
        XCTAssertEqual(presses, 2)
    }

    func testTheSetupGuideCanBeFinishedFromTheKeyboardAlone() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-models-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let access = FakeSetupAccess(.needed, .needed, .needed)
        let guide = SetupGuide(access: access)
        // Every address fails, so the button is pressed and nothing is downloaded.
        let offline = URLSessionConfiguration.ephemeral
        offline.protocolClasses = [NoNetwork.self]
        let installer = HaasModelInstaller(folder: HaasModelFolder(model: .current, root: directory, systemCache: directory.appendingPathComponent("cache")), configuration: offline)
        var recordings = 0
        let window = show(SetupGuideView(guide: guide, installer: installer) { recordings += 1 })
        defer { window.orderOut(nil) }
        press(.enter, in: window)
        XCTAssertEqual(guide.current, .systemAudio)
        press(.enter, in: window)
        XCTAssertEqual(guide.current, .transcription)
        press(.enter, in: window)
        XCTAssertEqual(installer.state, .absent, "one Return too many must not start a long download")
        press(.tab, in: window)
        press(.space, in: window)
        XCTAssertNotEqual(installer.state, .absent, "at \(String(describing: guide.current)), open: \(guide.isOpen), focus: \(String(describing: window.firstResponder))")
        access.states[.transcription] = .done
        guide.refresh()
        settle()
        XCTAssertTrue(guide.isComplete)
        press(.space, in: window)
        XCTAssertEqual(recordings, 1)
    }

    func testTermsAreAddedAndChangedFromTheKeyboardAlone() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-terms-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let stage = try SettingsStage(in: directory.appendingPathComponent("stage"))
        defer { stage.end() }
        let window = show(stage.view(at: .category(.dictionary), .init(terms: TermBook(store: TermStore(directory: directory)))))
        defer { window.orderOut(nil) }
        func type(_ text: String) {
            (window.firstResponder as? NSTextView)?.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            settle()
        }
        var typed: String? { (window.firstResponder as? NSTextView)?.string }
        var saved: [String] { TermStore(directory: directory).load().terms.map { "\($0.written)=\($0.readingsText)" } }

        window.makeFirstResponder(try XCTUnwrap(fields(in: window.contentView).first))
        settle()
        type("Haas")
        press(.enter, in: window)
        type("はーす")
        XCTAssertEqual(saved, [], "still being typed")
        press(.enter, in: window)
        XCTAssertEqual(saved, ["Haas=はーす"])
        // The cursor is back in the first line. A word without a reading takes Return twice.
        type("Norvexa")
        press(.enter, in: window)
        press(.enter, in: window)
        XCTAssertEqual(saved, ["Norvexa=", "Haas=はーす"])
        type("mis")
        press(.escape, in: window)
        XCTAssertEqual(typed ?? "", "", "Esc empties the line")

        // The first term, below the line to add to.
        let word = try XCTUnwrap(fields(in: window.contentView).dropFirst(2).first)
        XCTAssertEqual(word.stringValue, "Norvexa")
        window.makeFirstResponder(word)
        settle()
        press(.tab, in: window)
        type("のるべ")
        press(.escape, in: window)
        XCTAssertEqual(saved, ["Norvexa=", "Haas=はーす"], "Esc puts the old text back")

        window.makeFirstResponder(try XCTUnwrap(fields(in: window.contentView).dropFirst(3).first))
        settle()
        type("のるべくさ")
        press(.enter, in: window)
        XCTAssertEqual(saved, ["Norvexa=のるべくさ", "Haas=はーす"])
    }

    func testASelectedWordGoesToTheDictionaryFromItsRightClickMenu() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-add-term-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let (library, ids) = try DesignSnapshots.sampleLibrary(in: root)
        let item = try XCTUnwrap(library.items.first { $0.id == ids[0] })
        let book = TermBook(store: TermStore(directory: root))
        let window = show(MeetingDetailView(item: item, library: library, terms: TermBook(store: TermStore(directory: root))))
        defer { window.orderOut(nil) }
        // Without a selection the menu is the bubble's own.
        let text = try XCTUnwrap(bubbles(in: window.contentView).first)
        let page = try XCTUnwrap(window.contentView), place = text.convert(CGPoint(x: text.bounds.minX + 40, y: text.bounds.midY), to: nil)
        let event = NSEvent.mouseEvent(with: .rightMouseDown, location: place, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                       context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        // A view without a menu asks the one around it.
        let menu = sequence(first: page.hitTest(place), next: { $0?.superview }).prefix { $0 != nil }.lazy.compactMap { $0?.menu(for: event) }.first
        XCTAssertEqual(menu?.items.map(\.title), ["辞書に追加…"])

        let selected = try selectWord(in: window)
        let titles = chooseFirst(byRightClickAt: selected.place, in: window)
        settle(0.35)
        XCTAssertEqual(titles.first, "辞書に追加…")
        XCTAssertGreaterThan(titles.count, 2, "what macOS offers for text is still there")
        let sheet = try XCTUnwrap(window.attachedSheet)
        XCTAssertEqual(fields(in: sheet.contentView).map(\.stringValue), [selected.word, "", ""])
        window.endSheet(sheet)
    }

    func testTheMenuBarTakesTheSelectedWordOrTheMarkedBubble() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-add-term-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let (library, ids) = try DesignSnapshots.sampleLibrary(in: root)
        let item = try XCTUnwrap(library.items.first { $0.id == ids[0] })
        let menuBar = MenuBar()
        let window = show(WithMenuBar(menuBar: menuBar, content: MeetingDetailView(item: item, library: library, terms: TermBook(store: TermStore(directory: root)))))
        defer { window.orderOut(nil) }
        press(.down, in: window)
        try XCTUnwrap(menuBar.addTerm)()
        settle(0.35)
        var sheet = try XCTUnwrap(window.attachedSheet)
        XCTAssertEqual(fields(in: sheet.contentView).map(\.stringValue), ["", "", ""], "a bubble is not a word")
        press(.escape, in: sheet)
        settle(0.5)
        XCTAssertNil(window.attachedSheet)

        let word = try selectWord(in: window).word
        try XCTUnwrap(menuBar.addTerm)()
        settle(0.35)
        sheet = try XCTUnwrap(window.attachedSheet)
        XCTAssertEqual(fields(in: sheet.contentView).first?.stringValue, word)
        window.endSheet(sheet)
    }

    func testAMeetingFoundBySearchPlaysAndGivesAWordToTheDictionary() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-add-term-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try VoicePlayerTests.libraryWithAudio(in: root)
        let recorder = Recorder(library: library) { _ in throw CocoaError(.featureUnsupported) }
        let output = SilentOutput(), search = MeetingSearch(library: library)
        let window = show(MainView(
            recorder: recorder, library: library, guide: SetupGuide(access: FakeSetupAccess(.done, .done, .done)), terms: TermBook(store: TermStore(directory: root)),
            search: search, player: VoicePlayer(recorder: recorder, library: library, output: output)))
        defer { window.close() }
        search.open()
        settle(0.35)
        type("段取り", in: window)
        for _ in 0..<100 where search.found == nil { settle(0.05) }
        XCTAssertEqual(search.found?.results.first?.meeting.id, library.items[0].id)
        // The meeting, and then the line in it.
        press(.down, in: window)
        press(.down, in: window)
        press(.enter, in: window)
        settle(0.6)
        XCTAssertNotNil(search.place(in: library.items[0].id))
        press(.enter, in: window)
        XCTAssertEqual(output.last, "system.caf 11.5-18.3", "the line that was found")

        let selected = try selectWord(in: window)
        XCTAssertEqual(chooseFirst(byRightClickAt: selected.place, in: window).first, "辞書に追加…")
        settle(0.35)
        let sheet = try XCTUnwrap(window.attachedSheet)
        XCTAssertEqual(fields(in: sheet.contentView).first?.stringValue, selected.word)
        XCTAssertTrue(output.isPlaying, "one listens while correcting")
        window.endSheet(sheet)
    }

    func testAMistakeIsAddedFromTheKeyboardAloneAndNothingStartsByItself() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-add-term-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = TermBook(store: TermStore(directory: directory))
        book.update { $0.add(Term(written: "青葉台", readings: "あおばだい")!) }
        var saved: [String] { TermStore(directory: directory).load().terms.map { "\($0.written)=\($0.readingsText)" } }
        for canRetranscribe in [true, false] {
            var passes = 0, closed = 0
            let window = show(AddTermSheet(book: book, correction: TermCorrection(mistake: canRetranscribe ? "青葉大" : "青場台"), canRetranscribe: { canRetranscribe },
                                           retranscribe: { passes += 1 }, close: { closed += 1 }))
            defer { window.orderOut(nil) }
            let before = saved
            settle(0.35)
            press(.enter, in: window)
            XCTAssertEqual(saved, before, "without the right word nothing is added")
            type("青葉台", in: window)
            press(.enter, in: window)
            XCTAssertEqual(saved, [canRetranscribe ? "青葉台=あおばだい、青葉大" : "青葉台=あおばだい、青葉大、青場台"], "the term that is there gets it")
            XCTAssertEqual(book.list.terms.map(\.readingsText), TermStore(directory: directory).load().terms.map(\.readingsText))
            XCTAssertEqual([passes, closed], [0, 0])
            settle(0.35)
            press(.enter, in: window)
            XCTAssertEqual([passes, closed], [0, 1], "Return leaves the meeting as it is")
            press(.enter, in: window, modifiers: .command)
            XCTAssertEqual(passes, canRetranscribe ? 1 : 0, "「この会議を清書し直す」, where there is one")
        }
    }

    func testTheSettingsAreWalkedThroughFromTheKeyboardAlone() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-settings-keys-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let stage = try SettingsStage(in: directory)
        defer { stage.end() }
        let window = show(stage.view(.init()))
        defer { window.orderOut(nil) }
        XCTAssertEqual(stage.route.page, .category(.general))
        press(.up, in: window)
        XCTAssertEqual(stage.route.page, .category(.general), "the list has an end")
        for category in SettingsCategory.allCases.dropFirst() {
            press(.down, in: window)
            XCTAssertEqual(stage.route.page, .category(category))
        }
        press(.down, in: window)
        XCTAssertEqual(stage.route.page, .category(.connections))

        // A page has the keyboard on its way back, and its row has it afterwards.
        stage.route.open(.webhooks)
        settle(0.35)
        press(.space, in: window)
        XCTAssertEqual(stage.route.page, .category(.connections))
        settle(0.35)
        press(.enter, in: window)
        XCTAssertEqual(stage.route.page, .webhooks)
        settle(0.35)
        press(.enter, in: window)
        settle(0.35)
        XCTAssertEqual(stage.route.page, .category(.connections))
    }

    func testAWebhookIsSetUpFromTheKeyboardAlone() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-webhook-keys-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let addresses = InMemoryWebhookAddresses()
        let webhooks = WebhookService(store: WebhookStore(directory: directory), addresses: addresses)
        let stage = try SettingsStage(in: directory.appendingPathComponent("stage"))
        defer { stage.end() }
        stage.route.open(.webhooks)
        let window = show(stage.view(.init(webhooks: webhooks)))
        defer { window.orderOut(nil) }
        func type(_ text: String) {
            (window.firstResponder as? NSTextView)?.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            settle()
        }
        var typed: String? { (window.firstResponder as? NSTextView)?.string }

        click(try XCTUnwrap(fields(in: window.contentView).first))
        settle()
        type("http://hooks.example.com/a")
        press(.enter, in: window)
        XCTAssertEqual(webhooks.state.endpoints.count, 0)
        XCTAssertEqual(typed, "http://hooks.example.com/a", "what was refused can be corrected")
        press(.escape, in: window)
        type("https://hooks.example.com/a")
        press(.enter, in: window)
        XCTAssertEqual(webhooks.state.endpoints.count, 0, "Return goes on to the label")
        type("議事録の要約")
        press(.enter, in: window)
        let id = try XCTUnwrap(webhooks.state.endpoints.first?.id)
        XCTAssertEqual(webhooks.state.endpoints.first?.label, "議事録の要約")
        XCTAssertEqual(typed ?? "", "", "the URL does not stay on the screen")
        // The cursor is back in the first line. One without a label takes Return twice, or a way out.
        type("https://hooks.example.com/second")
        press(.enter, in: window)
        press(.enter, in: window)
        type("https://hooks.example.com/third")
        press(.tab, in: window)
        XCTAssertEqual(webhooks.state.endpoints.count, 2, "the label is a part of the line")
        stage.route.back()
        settle(0.35)
        XCTAssertEqual(webhooks.state.endpoints.map(\.label), ["議事録の要約", nil, nil])

        // The receiver's own page.
        stage.route.open(.webhook(id))
        settle(0.35)
        window.makeFirstResponder(try XCTUnwrap(fields(in: window.contentView).first))
        settle()
        XCTAssertEqual(typed, "議事録の要約")
        window.firstResponder?.selectAll(nil)
        type("mis")
        press(.escape, in: window)
        XCTAssertEqual(fields(in: window.contentView).first?.stringValue, "議事録の要約", "Esc puts the old label back")
        for (label, saved) in [("要約のエージェント", "要約のエージェント"), (" \u{3000}", nil), ("通知", "通知")] {
            window.makeFirstResponder(try XCTUnwrap(fields(in: window.contentView).first))
            settle()
            window.firstResponder?.selectAll(nil)
            type(label)
            press(saved == nil ? .tab : .enter, in: window)
            XCTAssertEqual(webhooks.state.endpoints.first?.label, saved)
            XCTAssertEqual(fields(in: window.contentView).first?.stringValue, saved ?? "")
        }
        window.makeFirstResponder(try XCTUnwrap(fields(in: window.contentView).dropFirst().first))
        settle()
        type("https://hooks.example.com/b")
        press(.tab, in: window)
        XCTAssertEqual(addresses.load(id)?.url.path, "/b", "leaving the line takes it")
        window.makeFirstResponder(try XCTUnwrap(fields(in: window.contentView).last))
        settle()
        let key = WebhookKey()
        type(key.text)
        XCTAssertNil(webhooks.key(of: id), "still being typed")
        press(.enter, in: window)
        XCTAssertEqual(webhooks.key(of: id), key.text)
        XCTAssertEqual(typed ?? "", "", "nor does the key")
    }

    /// SwiftUI gives the letters of a Japanese word to the page only when the word is confirmed. The
    /// placeholder must go with the first letter all the same.
    func testNoPlaceholderIsLeftUnderAWordStillBeingConverted() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-placeholders-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let stage = try SettingsStage(in: directory.appendingPathComponent("stage"))
        defer { stage.end() }
        let terms = try DesignSnapshots.sampleTerms(12, in: directory.appendingPathComponent("terms"))
        let webhooks = try DesignSnapshots.sampleWebhooks(in: directory.appendingPathComponent("webhooks"), [nil])
        // How many empty fields with a placeholder take Japanese. Those of a key do not.
        let pages: [(SettingsPage, SettingsStage.Setup, Int)] = [
            (.category(.dictionary), .init(terms: terms), 4),
            (.webhooks, .init(webhooks: webhooks), 2),
            (.webhook(webhooks.state.endpoints[0].id), .init(webhooks: webhooks), 2),
            (.sync, .init(), 1),
        ]
        for (page, setup, count) in pages {
            let window = show(stage.view(at: page, setup))
            defer { window.orderOut(nil) }
            for index in 0..<count {
                let name = "field \(index) of \(page)"
                // Looked up each time, because a search makes the rows anew.
                let empty = fields(in: window.contentView).filter { $0.stringValue.isEmpty && !($0 is NSSecureTextField) }
                let field = try XCTUnwrap(empty.dropFirst(index).first, name)
                window.makeFirstResponder(field)
                field.scrollToVisible(field.bounds)
                settle()
                XCTAssertTrue(try showsPlaceholder(field), "\(name) is empty")
                convert("あ", in: window)
                XCTAssertFalse(try showsPlaceholder(field), "\(name) has a letter still being converted")
                convert("", in: window)
                XCTAssertTrue(try showsPlaceholder(field), "the conversion in \(name) was given up")
                convert("い", in: window)
                type("胃", in: window)
                XCTAssertFalse(try showsPlaceholder(field), "\(name) has a confirmed word")
                let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
                editor.selectAll(nil)
                convert("う", in: window)
                XCTAssertFalse(try showsPlaceholder(field), "another word is typed over the one in \(name)")
                convert("", in: window)
                XCTAssertTrue(try showsPlaceholder(field), "\(name) was typed over and then given up")
                type("鵜", in: window)
                editor.selectAll(nil)
                editor.deleteBackward(nil)
                settle()
                XCTAssertTrue(try showsPlaceholder(field), "\(name) is empty again")
            }
        }
    }

    private final class MenuBar {
        var menu: MeetingMenu?
        var addTerm: (() -> Void)?
    }

    /// Holds what the menu bar would act on.
    private struct WithMenuBar<Content: View>: View {
        let menuBar: MenuBar
        let content: Content
        @FocusedValue(\.meetingMenu) private var menu
        @FocusedValue(\.addTerm) private var addTerm

        var body: some View {
            menuBar.addTerm = addTerm
            return content.onChange(of: menu?.open, initial: true) { menuBar.menu = menu }
        }
    }

    /// The text of each bubble on the page, from the top.
    private func bubbles(in view: NSView?) -> [NSTextField] {
        if let text = view as? NSTextField, !text.isEditable, text.isSelectable { return [text] }
        return (view?.subviews ?? []).flatMap(bubbles)
    }

    /// Selects a word of the first bubble with a double click.
    private func selectWord(in window: NSWindow) throws -> (word: String, place: CGPoint) {
        let text = try XCTUnwrap(bubbles(in: window.contentView).first)
        let place = text.convert(CGPoint(x: text.bounds.minX + 40, y: text.bounds.midY), to: nil)
        for count in [1, 2] { click(place, of: window, count: count) }
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        let word = (editor.string as NSString).substring(with: editor.selectedRange())
        XCTAssertFalse(word.isEmpty)
        return (word, place)
    }

    /// The titles of the menu over a selected text, of which it chooses the first.
    private func chooseFirst(byRightClickAt location: CGPoint, in window: NSWindow) -> [String] {
        let show = SelectionMenuAnchor.show
        defer { SelectionMenuAnchor.show = show }
        var titles: [String] = []
        SelectionMenuAnchor.show = { menu, _, _ in
            titles = menu.items.map(\.title)
            menu.performActionForItem(at: 0)
        }
        NSApp.sendEvent(NSEvent.mouseEvent(with: .rightMouseDown, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
        return titles
    }

    private func field(in view: NSView?) -> NSTextField? {
        if let field = view as? NSTextField, field.isEditable { return field }
        return view?.subviews.lazy.compactMap { self.field(in: $0) }.first
    }

    private func fields(in view: NSView?) -> [NSTextField] {
        if let field = view as? NSTextField, field.isEditable { return [field] }
        return (view?.subviews ?? []).flatMap(fields)
    }

    /// The letters an input method underlines until they are confirmed, whatever the input source of this Mac.
    private func convert(_ letters: String, in window: NSWindow) {
        (window.firstResponder as? NSTextView)?.setMarkedText(letters, selectedRange: NSRange(location: letters.utf16.count, length: 0),
                                                              replacementRange: NSRange(location: NSNotFound, length: 0))
        settle()
    }

    /// Whether anything is drawn in the field after one letter and the cursor.
    private func showsPlaceholder(_ field: NSTextField) throws -> Bool {
        let page = try XCTUnwrap(field.window?.contentView)
        let bitmap = try XCTUnwrap(page.bitmapImageRepForCachingDisplay(in: page.bounds))
        page.cacheDisplay(in: page.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / page.bounds.width
        var place = page.convert(field.bounds, from: field)
        if !page.isFlipped { place.origin.y = page.bounds.height - place.maxY }
        let (left, right) = (Int((place.minX + 21) * scale), Int((place.maxX - 4) * scale))
        let (top, bottom) = (Int((place.minY + 2) * scale), Int((place.maxY - 2) * scale))
        let ground = try XCTUnwrap(bitmap.colorAt(x: right, y: top))
        for x in left..<right {
            for y in top..<bottom where bitmap.colorAt(x: x, y: y) != ground { return true }
        }
        return false
    }

    /// Types into what has the keyboard, whatever the input source of this Mac.
    private func type(_ text: String, in window: NSWindow) {
        (window.firstResponder as? NSTextView)?.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        settle()
    }

    /// Clicks one point after another, each from the top left of the page, until a text field is up.
    private func clickUntilTyping(in window: NSWindow, along points: [CGPoint]) {
        for point in points where field(in: window.contentView) == nil { click(point, in: window) }
        settle(0.35)
    }

    private func click(_ point: CGPoint, in window: NSWindow) {
        guard let page = window.contentView else { return }
        let y = page.safeAreaInsets.top + point.y
        click(page.convert(CGPoint(x: point.x, y: page.isFlipped ? y : page.bounds.height - y), to: nil), of: window)
    }

    private func click(_ field: NSTextField) {
        guard let window = field.window else { return }
        click(field.convert(CGPoint(x: field.bounds.midX, y: field.bounds.midY), to: nil), of: window)
    }

    private func click(_ location: CGPoint, of window: NSWindow, count: Int = 1) {
        // Both wait in the queue, because a text field takes the button's release from there itself.
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            NSApp.postEvent(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1)!, atStart: false)
        }
        while let event = NSApp.nextEvent(matching: [.leftMouseDown, .leftMouseUp], until: Date().addingTimeInterval(0.03), inMode: .default, dequeue: true) {
            NSApp.sendEvent(event)
        }
    }

    private func show(_ view: some View) -> NSWindow {
        let window = KeyWindow(contentRect: CGRect(x: -20000, y: -20000, width: 600, height: 680),
                               styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.makeKeyAndOrderFront(nil)
        // A click, so no test starts in the keyboard navigation another left on.
        NSApp.sendEvent(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                           context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
        settle()
        return window
    }

    private func picture(of window: NSWindow) throws -> Data {
        let view = try XCTUnwrap(window.contentView)
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return try XCTUnwrap(bitmap.tiffRepresentation)
    }

    private func press(_ key: Key, in window: NSWindow, modifiers: NSEvent.ModifierFlags = []) {
        let characters = switch key {
        case .up: "\u{F700}"
        case .down: "\u{F701}"
        case .left: "\u{F702}"
        case .right: "\u{F703}"
        case .space: " "
        case .enter: "\r"
        case .tab: "\t"
        case .escape: "\u{1B}"
        case .delete: "\u{7F}"
        }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: window.windowNumber, context: nil, characters: characters,
                                         charactersIgnoringModifiers: characters, isARepeat: false, keyCode: key.rawValue)!
            NSApp.sendEvent(event)
        }
        settle()
    }

    private func settle(_ seconds: TimeInterval = 0.15) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        // On a slow Mac one page can take longer than that. What it has queued by then still counts, and
        // so does what that queues: a page that comes up asks for the keyboard, and only then gets it.
        for _ in 0..<5 {
            var isDone = false
            DispatchQueue.main.async { isDone = true }
            while !isDone { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01)) }
        }
    }
}

private final class NoNetwork: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
    override func stopLoading() {}
}
