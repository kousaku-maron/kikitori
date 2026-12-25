import AppKit
import MeetingCore
import SwiftUI

/// One page at a time: the setup guide while something is missing, the list, or a meeting opened
/// from it. The meeting being recorded is one of them, and opens by itself when the recording
/// starts. On every other page the dock says that a recording runs, leads back to it, and stops it.
struct MainView: View {
    @ObservedObject var recorder: Recorder
    @ObservedObject var library: MeetingLibrary
    @ObservedObject var guide: SetupGuide
    private let terms: TermBook?
    @StateObject private var search: MeetingSearch
    @State private var selection: MeetingSelection
    @State private var request: DetailRequest?
    @State private var dismissed: Notice?
    /// What to delete once the user says so.
    @State private var deleting: Deletion?
    @State private var deleteKeyClaimed = false
    /// Not observed here: only the bubbles draw what it does.
    @State private var player: VoicePlayer
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let renaming: MeetingFolders.Folder.ID?

    /// `selection`, `renaming`, `editing`, and `search` set the opening state, for rendering previews.
    init(recorder: Recorder, library: MeetingLibrary, guide: SetupGuide, terms: TermBook? = nil, selection: MeetingSelection = MeetingSelection(),
         renaming: MeetingFolders.Folder.ID? = nil, editing: DetailRequest.Field? = nil, search: MeetingSearch? = nil,
         player: VoicePlayer? = nil) {
        self.recorder = recorder
        self.library = library
        self.guide = guide
        self.terms = terms
        _search = StateObject(wrappedValue: search ?? MeetingSearch(library: library))
        _selection = State(initialValue: selection)
        _request = State(initialValue: editing.map { DetailRequest(field: $0) })
        _player = State(initialValue: player ?? VoicePlayer(recorder: recorder, library: library))
        self.renaming = renaming
    }

    var body: some View {
        ZStack {
            switch page {
            case .recording:
                RecorderScreen(recorder: recorder, library: library, request: $request, close: { selection.close() })
            case .setup:
                SetupGuideView(guide: guide) {
                    guide.close()
                    record()
                }
            case .meeting(let item):
                page(notices) {
                    MeetingDetailView(item: item, library: library, request: request, place: search.place(in: item.id), bottomInset: dockedRecording == nil ? Space.xxl : Space.dock, player: player, terms: terms,
                                      delete: { deleting = $0 }, close: { selection.close() }).id(item.id)
                }
            case .list:
                page(notices) {
                    MeetingListView(library: library, selection: $selection, record: recorder.isIdle ? record : nil, rename: { edit(.title, of: $0) },
                                    delete: { deleting = $0 }, renaming: renaming, search: search)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(reduceMotion ? nil : Motion.page, value: page.name)
        .dock(isShown: dockedRecording != nil) {
            if let since = dockedRecording?.startedAt {
                RecordingDock(since: since, open: openRecording, stop: recorder.stop)
            }
        }
        .background(Theme.page)
        .stops(player, leaving: page.name)
        .focusedSceneValue(\.meetingMenu, meetingMenu)
        .toolbar {
            // Without the window's title, nothing else would push the buttons to the right.
            ToolbarItem(placement: .principal) { Spacer() }
            // A meeting adds it itself, after its own buttons.
            if !page.isMeeting { SettingsGear() }
        }
        .toolbarBackground(.hidden, for: .windowToolbar)
        .onPreferenceChange(DeleteKeyClaim.self) { claimed in MainActor.assumeIsolated { deleteKeyClaimed = claimed } }
        .confirmsDeletion($deleting) { deletion in
            dismissed = nil
            switch deletion.part {
            case .meeting: library.delete(deletion.items)
            case .audio: library.deleteAudio(deletion.items)
            }
        }
        .onAppear { library.refresh() }
        .onChange(of: library.items.map(\.id)) { _, ids in selection.keep(Set(ids)) }
        .onChange(of: selection.opened) { _, opened in if opened == nil { request = nil } }
        .onChange(of: recorder.recording?.id) { _, id in if id != nil { openRecording() } }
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
        if recorder.isStarting { return .recording }
        if guide.isOpen, recorder.isIdle { return .setup }
        if let id = recorder.recording?.id, id == selection.opened { return .recording }
        if let item = library.items.first(where: { $0.id == selection.opened }) { return .meeting(item) }
        return .list
    }

    /// The recording, while another page is up.
    private var dockedRecording: MeetingRecord? {
        if case .recording = page { nil } else { recorder.recording }
    }

    private func openRecording() {
        guard let id = recorder.recording?.id else { return }
        request = nil
        selection.open(id, visible: library.items.map(\.id).filter { library.folders.contains($0, in: selection.scope) })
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
        notices += recorder.problems
        if let notice = library.deletionError { notices.append(notice) }
        return notices.filter { $0 != dismissed }
    }

    private var meetingMenu: MeetingMenu? {
        guard !recorder.isStarting, !(guide.isOpen && recorder.isIdle) else { return nil }
        // The results take the place of the list, and what was selected in it.
        let selection = search.isOpen && selection.opened == nil ? MeetingSelection() : selection
        let openSearch: (() -> Void)? = selection.opened == nil && !library.items.isEmpty ? { search.open() } : nil
        return MeetingMenu(open: selection.single, selected: selection.meetings.sorted(),
                           edit: { field in if let id = selection.single { edit(field, of: id) } },
                           hasDeleteKey: !deleteKeyClaimed, delete: { deleting = $0 },
                           search: openSearch)
    }

    /// Starts typing over a name in a meeting, opening the meeting first if it is not.
    private func edit(_ field: DetailRequest.Field, of meeting: String) {
        if selection.opened != meeting { selection.open(meeting, visible: [meeting]) }
        request = DetailRequest(field: field)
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

/// On a meeting's page: back to the list, with the arrow, ⌘[, or Esc.
struct BackToList: ViewModifier {
    /// While a name is being typed, Esc puts the old one back instead.
    let hasEscapeKey: Bool
    /// nil while there is no way back.
    let close: (() -> Void)?

    func body(content: Content) -> some View {
        content
            .background {
                Button("会議の一覧に戻る") { close?() }.keyboardShortcut(hasEscapeKey ? KeyboardShortcut(.escape, modifiers: []) : nil)
                    .opacity(0).accessibilityHidden(true).focusable(false)
            }
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    Button { close?() } label: { Label("会議", systemImage: "chevron.left") }
                        .keyboardShortcut("[", modifiers: .command).help("会議の一覧に戻る（esc）").disabled(close == nil)
                }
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
