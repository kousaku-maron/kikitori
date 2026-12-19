import AppKit
import SwiftUI

/// One page at a time: the setup guide while something is missing, the list, a meeting opened from
/// it, or the recording from 録音開始 until the final pass ends. Then the new meeting opens.
struct MainView: View {
    @ObservedObject var recorder: Recorder
    @ObservedObject var library: MeetingLibrary
    @ObservedObject var guide: SetupGuide
    @State private var selection: MeetingSelection
    @State private var request: DetailRequest?
    @State private var dismissed: Notice?
    /// The meetings to delete once the user says so.
    @State private var deleting: [MeetingLibrary.Item] = []
    @State private var deleteKeyClaimed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let renaming: MeetingFolders.Folder.ID?

    /// `selection`, `renaming`, and `editing` set the opening state, for rendering previews.
    init(recorder: Recorder, library: MeetingLibrary, guide: SetupGuide, selection: MeetingSelection = MeetingSelection(),
         renaming: MeetingFolders.Folder.ID? = nil, editing: DetailRequest.Field? = nil) {
        self.recorder = recorder
        self.library = library
        self.guide = guide
        _selection = State(initialValue: selection)
        _request = State(initialValue: editing.map { DetailRequest(field: $0) })
        self.renaming = renaming
    }

    var body: some View {
        ZStack {
            switch page {
            case .recording: RecorderScreen(recorder: recorder)
            case .setup:
                SetupGuideView(guide: guide) {
                    guide.close()
                    record()
                }
            case .meeting(let item):
                page(notices) {
                    MeetingDetailView(item: item, library: library, request: request,
                                      delete: { confirmDeleting([item.id]) }, close: { selection.close() }).id(item.id)
                }
            case .list:
                page(notices) {
                    MeetingListView(library: library, selection: $selection, record: record, rename: { edit(.title, of: $0) },
                                    deleteMeetings: confirmDeleting, renaming: renaming)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(reduceMotion ? nil : Motion.page, value: page.name)
        .background(Theme.page)
        .focusedSceneValue(\.meetingMenu, meetingMenu)
        .toolbar {
            // Without the window's title, nothing else would push the buttons to the right.
            ToolbarItem(placement: .principal) { Spacer() }
            // A meeting adds it itself, after its own buttons.
            if !page.isMeeting { SettingsGear() }
        }
        .toolbarBackground(.hidden, for: .windowToolbar)
        .onPreferenceChange(DeleteKeyClaim.self) { claimed in MainActor.assumeIsolated { deleteKeyClaimed = claimed } }
        .confirmationDialog("\(deleting.count) 件の会議を削除します",
                            isPresented: Binding(get: { !deleting.isEmpty }, set: { if !$0 { deleting = [] } }), presenting: deleting) { items in
            // No destructive role, which macOS draws in red. Its own key, ⌘D, keeps it from being
            // the default button: nothing brings a meeting back, so Return must not delete.
            Button("削除") {
                dismissed = nil
                library.delete(items)
            }
            .keyboardShortcut("d", modifiers: .command)
            Button("キャンセル", role: .cancel) {}
        } message: { items in
            let name = items.count == 1 ? items.first.map { "「\($0.record.displayTitle)」の" } ?? "" : ""
            let size = items.reduce(0) { $0 + MeetingStore.size(of: $1.folder) }.formatted(.byteCount(style: .file))
            Text("\(name)録音と文字起こしを消します。\n元に戻せません。\(size) が空きます。")
        }
        .onAppear { library.refresh() }
        .onChange(of: library.items.map(\.id)) { _, ids in selection.keep(Set(ids)) }
        .onChange(of: selection.opened) { _, opened in if opened == nil { request = nil } }
        .onChange(of: recorder.isIdle) { _, idle in
            library.refresh()
            guard idle, let id = recorder.result?.folder.lastPathComponent else { return }
            let visible = library.items.map(\.id).filter { library.folders.contains($0, in: selection.scope) }
            selection.open(id, visible: visible)
        }
    }

    private enum Page {
        case recording, setup, list
        case meeting(MeetingLibrary.Item)

        var isMeeting: Bool { if case .meeting = self { true } else { false } }

        var name: String {
            switch self {
            case .recording: "recording"
            case .setup: "setup"
            case .list: "list"
            case .meeting(let item): item.id
            }
        }
    }

    private var page: Page {
        if !recorder.isIdle { return .recording }
        if guide.isOpen { return .setup }
        if let item = library.items.first(where: { $0.id == selection.opened }) { return .meeting(item) }
        return .list
    }

    private func page(_ notices: [Notice], @ViewBuilder content: () -> some View) -> some View {
        VStack(spacing: 0) {
            ForEach(notices) { notice in
                NoticeBanner(notice: notice, act: { if $0 == .openSetup { guide.open() } }, dismiss: { dismissed = notice })
                    .padding(.top, Space.s).column()
            }
            content()
        }
    }

    private var notices: [Notice] {
        var notices: [Notice] = []
        if case .failed(let notice) = recorder.phase { notices.append(notice) }
        if let notice = recorder.notice { notices.append(notice) }
        if let notice = library.deletionError { notices.append(notice) }
        return notices.filter { $0 != dismissed }
    }

    private var meetingMenu: MeetingMenu? {
        guard recorder.isIdle, !guide.isOpen else { return nil }
        return MeetingMenu(open: selection.single, selected: selection.meetings.sorted(),
                           edit: { field in if let id = selection.single { edit(field, of: id) } },
                           hasDeleteKey: !deleteKeyClaimed, delete: { confirmDeleting(selection.meetings.sorted()) })
    }

    /// Starts typing over a name in a meeting, opening the meeting first if it is not.
    private func edit(_ field: DetailRequest.Field, of meeting: String) {
        if selection.opened != meeting { selection.open(meeting, visible: [meeting]) }
        request = DetailRequest(field: field)
    }

    private func confirmDeleting(_ meetings: [String]) {
        let items = library.items.filter { meetings.contains($0.id) }
        guard library.deletionBlock(items) == nil else { return }
        deleting = items
    }

    private func record() {
        dismissed = nil
        Task { await recorder.toggle() }
    }
}

/// In the window's corner on every page, far from 停止.
struct SettingsGear: ToolbarContent {
    var body: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            SettingsLink { Label("設定", systemImage: "gearshape") }.help("設定を開く（⌘,）")
        }
    }
}

/// Asks the open meeting to start editing one of its names. Every request is a new one.
struct DetailRequest: Equatable {
    enum Field { case title, speaker }

    let field: Field
    private let id = UUID()

    init(field: Field) { self.field = field }
}

/// The 録音開始 button. The space bar presses it too, except while a name is being typed.
struct RecordButton: View {
    let action: () -> Void
    var shortcutEnabled = true
    /// Draws the hover state, for previews.
    var previewHover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.s) {
                RecordingDot()
                Text("録音開始").type(.dock, strong: true).foregroundStyle(Theme.onDock)
                KeyHint(key: "space", color: Theme.onDockFaint).padding(.leading, Space.xs)
            }
        }
        .buttonStyle(RaisedButtonStyle(hovering: previewHover))
        .keyboardShortcut(shortcutEnabled ? KeyboardShortcut(.space, modifiers: []) : nil)
        .help("録音を始める（スペースキー）")
        .accessibilityLabel("録音開始")
    }
}
