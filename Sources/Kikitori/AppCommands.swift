import AppKit
import MeetingCore
import SwiftUI

/// What the menu bar acts on: the open meeting, or the ones selected in the list.
struct MeetingMenu {
    let open: String?
    let selected: [String]
    let edit: (DetailRequest.Field) -> Void
    /// False while ⌘⌫ means something else on the page.
    let hasDeleteKey: Bool
    /// Asks before it deletes.
    let delete: (Deletion) -> Void
    /// Opens the search; nil away from the list.
    let search: (() -> Void)?
}

extension FocusedValues {
    @Entry var meetingMenu: MeetingMenu?
}

/// The menu bar holds every action, so each one can be reached without a mouse: the ones on a
/// right-click menu or a drag are here too.
struct AppCommands: Commands {
    @ObservedObject var recorder: Recorder
    @ObservedObject var library: MeetingLibrary
    @ObservedObject var guide: SetupGuide
    @ObservedObject var updates: Updates
    @FocusedValue(\.meetingMenu) private var menu
    @FocusedValue(\.addTerm) private var addTerm
    @AppStorage(TextSize.key) private var textSize = TextSize.medium

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            if AppEdition.current.updatesItself {
                Button("更新を確かめる…", action: updates.check).disabled(!updates.canCheck)
            }
        }
        CommandGroup(after: .appSettings) {
            Button("録音の準備を確かめる…", action: guide.open).disabled(!recorder.isIdle)
        }
        CommandGroup(after: .toolbar) {
            Button("文字を大きくする") { textSize = textSize.stepped(by: 1) }
                .keyboardShortcut("+", modifiers: .command).disabled(textSize == .large)
            Button("文字を小さくする") { textSize = textSize.stepped(by: -1) }
                .keyboardShortcut("-", modifiers: .command).disabled(textSize == .small)
            Divider()
        }
        CommandMenu("会議") {
            Button(recorder.recording == nil ? "録音開始" : "停止") {
                guide.close()
                Task { await recorder.toggle() }
            }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(recorder.isStarting)
            // The list holds ⌘F, which in the settings searches the dictionary.
            Button("会議を探す") { menu?.search?() }.disabled(menu?.search == nil)
            Divider()
            Button("題名を変更") { menu?.edit(.title) }.disabled(openItem == nil)
            Button("話者の名前を直す") { menu?.edit(.speaker) }.disabled(!isReady)
            Button("辞書に追加…") { addTerm?() }.keyboardShortcut("d", modifiers: [.command, .shift]).disabled(addTerm == nil)
            Menu("エクスポート") { if let openItem { ExportButtons(item: openItem, library: library, hasShortcut: true) } }.disabled(!isReady)
            RetranscribeButton(item: openItem, library: library)
            Button("Finder で表示") { if let openItem { NSWorkspace.shared.activateFileViewerSelecting([openItem.folder]) } }
                .disabled(openItem == nil)
            Divider()
            MoveMenu(library: library, meetings: menu?.selected ?? [])
            Divider()
            DeleteButtons(library: library, meetings: menu?.selected ?? [],
                          shortcut: menu?.hasDeleteKey == true ? KeyboardShortcut(.delete, modifiers: .command) : nil) { menu?.delete($0) }
        }
    }

    private var openItem: MeetingLibrary.Item? { library.items.first { $0.id == menu?.open } }

    private var isReady: Bool {
        openItem.map { library.isSettled($0) && library.activity[$0.id] == nil } ?? false
    }
}
