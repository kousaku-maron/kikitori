import AppKit
import SwiftUI
import XCTest
@testable import Kikitori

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
        override var isKeyWindow: Bool { true }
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
        press(.escape, in: window)
        press(.left, in: window)
        XCTAssertFalse(claimed, "未分類 cannot be deleted")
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

    func testTheSetupGuideCanBeFinishedFromTheKeyboardAlone() {
        let guide = SetupGuide(access: FakeSetupAccess(.needed, .needed, .needed))
        var recordings = 0
        let window = show(SetupGuideView(guide: guide) { recordings += 1 })
        defer { window.orderOut(nil) }
        press(.enter, in: window)
        XCTAssertEqual(guide.current, .systemAudio)
        press(.enter, in: window)
        XCTAssertEqual(guide.current, .transcription)
        XCTAssertTrue(window.firstResponder is NSTextView, "the key field is ready to type in")
        (window.firstResponder as? NSTextView)?.insertText("sample", replacementRange: NSRange(location: NSNotFound, length: 0))
        settle()
        press(.enter, in: window)
        XCTAssertTrue(guide.isComplete)
        press(.space, in: window)
        XCTAssertEqual(recordings, 1)
    }

    func testChoosingAModelShowsWhatItNeeds() {
        final class Choice: ObservableObject { @Published var model = TranscriptionModel.whisperTurbo }
        struct Picker: View {
            @ObservedObject var choice: Choice
            let installer: HaasModelInstaller
            let save: (String) -> Bool

            var body: some View {
                ModelPicker(model: $choice.model, installer: installer, hasKey: true, saveKey: save, focusesKey: true)
            }
        }
        let choice = Choice()
        var saved: [String] = []
        let installer = HaasModelInstaller(state: .absent, receivedBytes: 0)
        let window = show(Picker(choice: choice, installer: installer) { saved.append($0); return true })
        defer { window.orderOut(nil) }
        func keyFields(in view: NSView?) -> Int {
            (view is NSSecureTextField ? 1 : 0) + (view?.subviews ?? []).map(keyFields).reduce(0, +)
        }
        XCTAssertEqual(keyFields(in: window.contentView), 1)

        // The cursor gets there a moment after the field shows; a slow machine takes longer.
        let deadline = Date().addingTimeInterval(5)
        while !(window.firstResponder is NSTextView), Date() < deadline { settle() }
        XCTAssertTrue(window.firstResponder is NSTextView, "the key field is ready to type in")
        (window.firstResponder as? NSTextView)?.insertText(" sample ", replacementRange: NSRange(location: NSNotFound, length: 0))
        settle()
        press(.enter, in: window)
        XCTAssertEqual(saved, ["sample"])

        press(.tab, in: window)
        press(.space, in: window)
        XCTAssertEqual(choice.model, .whisper, "the next row, from the keyboard")
        XCTAssertEqual(keyFields(in: window.contentView), 1)
        choice.model = .haas
        settle()
        XCTAssertEqual(keyFields(in: window.contentView), 0, "the model on this Mac needs no key")
    }

    func testTermsAreAddedAndChangedFromTheKeyboardAlone() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-terms-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let window = show(TermsSection(book: TermBook(store: TermStore(directory: directory)), model: .haas).padding())
        defer { window.orderOut(nil) }
        func fields(in view: NSView?) -> [NSTextField] {
            if let field = view as? NSTextField, field.isEditable { return [field] }
            return (view?.subviews ?? []).flatMap(fields)
        }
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

    private func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.15)) }
}
