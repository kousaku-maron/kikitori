import AppKit
import SwiftUI
import XCTest
@testable import Kikitori

/// Sends real key events to the main window, offscreen. Nothing records: 録音開始 is counted instead.
@MainActor
final class KeyboardTests: XCTestCase {
    private final class State: ObservableObject {
        @Published var selection = SidebarSelection()
        var recordings = 0
        var renames = 0
    }

    private struct Host: View {
        @ObservedObject var state: State
        let library: MeetingLibrary

        var body: some View {
            MeetingSidebar(library: library, selection: $state.selection, record: { state.recordings += 1 },
                           renameMeeting: { state.renames += 1 })
        }
    }

    /// SwiftUI moves focus only in the key window, which an offscreen window of an inactive test never is.
    private final class KeyWindow: NSWindow {
        override var isKeyWindow: Bool { true }
    }

    private enum Key: UInt16 { case up = 126, down = 125, left = 123, right = 124, space = 49, enter = 36, tab = 48, escape = 53 }

    func testTheSidebarWorksFromTheKeyboardAlone() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-keys-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let (library, _) = try DesignSnapshots.sampleLibrary(in: root)
        let state = State()
        let window = show(Host(state: state, library: library))
        defer { window.orderOut(nil) }
        let order = library.items.map(\.id)

        press(.down, in: window)
        XCTAssertEqual(state.selection.openMeeting, order[0])
        press(.down, in: window)
        press(.down, in: window, modifiers: .shift)
        XCTAssertEqual(state.selection.meetings, [order[1], order[2]])
        press(.down, in: window)
        XCTAssertEqual(state.selection.openMeeting, order[3])
        press(.enter, in: window)
        XCTAssertEqual(state.renames, 1)
        press(.left, in: window)
        press(.down, in: window)
        XCTAssertEqual(state.selection.scope, .unfiled)
        press(.right, in: window)
        XCTAssertNotNil(state.selection.openMeeting)
        press(.space, in: window)
        XCTAssertEqual(state.recordings, 1)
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

    func testTheExportMenuOpensClaimsTheSpaceBarAndClosesWithEscape() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-keys-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let (library, _) = try DesignSnapshots.sampleLibrary(in: root)
        var claimed = false
        func detail(_ request: Int) -> AnyView {
            AnyView(MeetingDetailView(item: library.items[0], library: library, exportRequest: request)
                .onPreferenceChange(SpaceKeyClaim.self) { value in MainActor.assumeIsolated { claimed = value } })
        }
        let window = show(detail(0))
        defer { window.orderOut(nil) }
        XCTAssertFalse(claimed)
        (window.contentView as? NSHostingView<AnyView>)?.rootView = detail(1)
        settle()
        XCTAssertTrue(claimed)
        press(.escape, in: window)
        XCTAssertFalse(claimed)
        press(.down, in: window)
        XCTAssertTrue(claimed, "focus is back on the button, not lost with the menu")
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
