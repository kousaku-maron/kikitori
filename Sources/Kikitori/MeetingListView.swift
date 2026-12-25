import AppKit
import MeetingCore
import SwiftUI

/// The first page: the folders in a row, and under them the meetings by day, with 録音開始
/// floating below. A click opens a meeting. ⌘-click and ⇧-click select several, and a drag onto a
/// folder (or 未分類) files them. Folders are named in place.
/// The folders and the meetings are each one Tab stop. ↑↓ move through the meetings and, past the
/// first one, up to the folders; ←→ change the folder; ⇧↑↓ select several meetings. Return opens
/// the meeting, or renames the folder. ⌘⌫ deletes the folder, ⌘N makes one. On meetings, ⌘⌫ is in
/// the menu bar (`AppCommands`). ⌘F searches all meetings: what is typed takes the place of the title,
/// and what it finds that of the list.
struct MeetingListView: View {
    @ObservedObject var library: MeetingLibrary
    @Binding var selection: MeetingSelection
    @ObservedObject private var search: MeetingSearch
    /// Starts a recording; nil while one runs, when another dock takes the place of 録音開始.
    let record: (() -> Void)?
    /// Starts typing over a meeting's title.
    let rename: (String) -> Void
    /// Asks before it deletes.
    let delete: (Deletion) -> Void
    @State private var renaming: MeetingFolders.Folder.ID?
    @State private var nameDraft: String
    /// The name when the typing began. Another Mac may change it meanwhile.
    @State private var nameBefore: String
    @State private var dropTarget: MeetingScope?
    @State private var deleting: MeetingFolders.Folder?
    @State private var spaceClaimed = false
    @FocusState private var focus: Part?
    @ObservedObject private var navigation = KeyboardNavigation.shared
    @Environment(\.previewsFocus) private var previewsFocus
    @Environment(\.previewToday) private var previewToday
    @Environment(\.textSize) private var textSize

    private enum Part { case folders, meetings }

    init(library: MeetingLibrary, selection: Binding<MeetingSelection>, record: (() -> Void)?,
         rename: @escaping (String) -> Void = { _ in }, delete: @escaping (Deletion) -> Void = { _ in },
         renaming: MeetingFolders.Folder.ID? = nil, search: MeetingSearch? = nil) {
        self.library = library
        self.search = search ?? MeetingSearch(library: library)
        _selection = selection
        self.record = record
        self.rename = rename
        self.delete = delete
        _renaming = State(initialValue: renaming)
        let name = renaming.flatMap { id in library.folders.folders.first { $0.id == id }?.name } ?? ""
        _nameDraft = State(initialValue: name)
        _nameBefore = State(initialValue: name)
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: Space.m) {
                if search.isOpen { MeetingSearchField(search: search, selection: $selection, close: closeSearch) } else { heading }
                if !isEmpty, search.found == nil { folderBar }
                if let error = library.folderError { NoticeBanner(notice: error) }
            }
            .padding(.top, Space.l).padding(.bottom, Space.s).column()
            if isEmpty {
                EmptyPage(title: "最初の会議を録りましょう",
                          text: "会議が始まったら、スペースキーを押すだけです。\n会議の相手には何も入れてもらわず、音声はこの Mac に残ります。")
                    .padding(.bottom, Space.dock)
            } else if let found = search.found {
                MeetingSearchResults(found: found, search: search, selection: $selection)
            } else {
                meetingList
            }
        }
        .dock(isShown: record != nil) {
            if let record { RecordButton(action: record, shortcutEnabled: renaming == nil && !spaceClaimed && !search.isOpen) }
        }
        .onPreferenceChange(SpaceKeyClaim.self) { claimed in MainActor.assumeIsolated { spaceClaimed = claimed } }
        .preference(key: DeleteKeyClaim.self, value: renaming != nil || search.isOpen || (focus == .folders && chosenFolder != nil))
        .takesKeyboard(if: renaming == nil && !search.isOpen) { focus = .meetings }
        .confirmationDialog("フォルダ「\(deleting?.name ?? "")」を削除しますか？",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("削除", role: .destructive) { if let id = deleting?.id { deleteFolder(id) } }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("中の会議は未分類に戻ります。会議そのものは消えません。")
        }
    }

    private func closeSearch() {
        if var before = search.close() {
            before.keep(Set(library.items.map(\.id)))
            selection = before
        }
        focus = .meetings
    }

    private var isEmpty: Bool { library.items.isEmpty && library.folders.folders.isEmpty }

    private var heading: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("会議").type(.title).foregroundStyle(Theme.ink).accessibilityAddTraits(.isHeader)
            Spacer()
            if selection.meetings.count > 1 {
                Menu {
                    let targets = selection.meetings.sorted()
                    MoveMenu(library: library, meetings: targets) { startCreating(moving: targets) }
                } label: {
                    Text("\(selection.meetings.count) 件を移動 ▾").type(.body, strong: true).foregroundStyle(Theme.ink)
                        .padding(.horizontal, Space.l).frame(minHeight: Size.control)
                        .background(Capsule().fill(Theme.fill)).contentShape(Capsule())
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("選んだ \(selection.meetings.count) 件を移動")
                .help("フォルダへドラッグするか、ここから移動できます")
            }
            if !isEmpty { MeetingSearchButton(open: search.open) }
        }
    }

    private var folderBar: some View {
        Flow(spacing: Space.xs) {
            Flow(spacing: Space.xs) {
                scopeChip(.all, title: "すべて")
                scopeChip(.unfiled, title: "未分類")
                ForEach(library.folders.folders) { scopeChip(.folder($0.id), title: $0.name) }
            }
            .focusable()
            .focused($focus, equals: .folders)
            .focusEffectDisabled()
            .onKeyPress(.return) { renaming == nil ? renameSelectedFolder() : .ignored }
            .onKeyPress(keys: [.leftArrow, .rightArrow], action: changeFolder)
            .onKeyPress(.downArrow) {
                guard renaming == nil else { return .ignored }
                focus = .meetings
                if selection.meetings.isEmpty { selection.step(1, order: order) }
                return .handled
            }
            .onKeyPress(keys: [.delete, "\u{7F}"]) { press in
                guard press.modifiers.contains(.command), renaming == nil, let folder = chosenFolder else { return .ignored }
                deleting = folder
                return .handled
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("フォルダ")
            Button { startCreating(moving: []) } label: { Image(systemName: "plus").type(.icon) }
                .buttonStyle(ChipStyle(isChosen: false))
                .keyboardShortcut("n", modifiers: .command)
                .help("新しいフォルダ（⌘N）")
                .accessibilityLabel("新しいフォルダ")
        }
        // The first name, not its chip, lines up with the column.
        .padding(.horizontal, -Space.m)
    }

    private var meetingList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(days, id: \.date) { day in
                        let heading = DayHeading(day.date, today: previewToday ?? Date())
                        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                            Text(heading.title).type(.body, strong: true, digits: true).foregroundStyle(Theme.ink)
                            Text(heading.detail).type(.caption, digits: true).foregroundStyle(Theme.faintInk)
                        }
                        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
                        .padding(.top, Space.l).padding(.bottom, Space.xs)
                        ForEach(day.items) { meetingRow($0) }
                    }
                    if order.isEmpty {
                        Text("このフォルダに会議はありません。一覧から会議をドラッグして入れられます。")
                            .type(.body).foregroundStyle(Theme.faintInk).padding(.top, Space.l)
                    }
                }
                .padding(.bottom, Space.dock)
                .column()
            }
            .onChange(of: selection.lead) { _, lead in if let lead { proxy.scrollTo(lead) } }
            .onAppear { if let lead = selection.lead { proxy.scrollTo(lead, anchor: .center) } }
        }
        // With nothing selected there is no row to mark, so mark the list.
        .overlay(alignment: .top) {
            if showsFocus(.meetings), selection.meetings.isEmpty {
                Capsule().fill(Theme.accent).frame(height: 2).column()
            }
        }
        .focusable()
        .focused($focus, equals: .meetings)
        .focusEffectDisabled()
        .onKeyPress(keys: [.upArrow, .downArrow]) { press in
            if press.key == .upArrow, !press.modifiers.contains(.shift), selection.lead == nil || selection.lead == order.first {
                focus = .folders
            } else {
                selection.step(press.key == .upArrow ? -1 : 1, order: order, extending: press.modifiers.contains(.shift))
            }
            return .handled
        }
        .onKeyPress(keys: [.leftArrow, .rightArrow], action: changeFolder)
        .onKeyPress(.return) {
            guard let id = selection.single else { return .ignored }
            selection.open(id, visible: order)
            return .handled
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("会議、\(scopeTitle)")
    }

    private func changeFolder(_ press: KeyPress) -> KeyPress.Result {
        guard renaming == nil else { return .ignored }
        selection.stepScope(press.key == .leftArrow ? -1 : 1, order: [.all, .unfiled] + library.folders.folders.map { .folder($0.id) })
        return .handled
    }

    private func showsFocus(_ part: Part) -> Bool {
        (focus == part && navigation.isActive) || (previewsFocus && part == .meetings)
    }

    private var visibleItems: [MeetingLibrary.Item] {
        library.items.filter { library.folders.contains($0.id, in: selection.scope) }
    }

    private var order: [String] { visibleItems.map(\.id) }

    /// Newest first, as the library has them.
    private var days: [(date: Date, items: [MeetingLibrary.Item])] {
        Dictionary(grouping: visibleItems) { Calendar.current.startOfDay(for: $0.record.startedAt) }
            .map { ($0.key, $0.value) }.sorted { $0.0 > $1.0 }
    }

    private var chosenFolder: MeetingFolders.Folder? {
        guard case .folder(let id) = selection.scope else { return nil }
        return library.folders.folders.first { $0.id == id }
    }

    private var scopeTitle: String {
        switch selection.scope {
        case .all: "すべて"
        case .unfiled: "未分類"
        case .folder(let id): library.folders.folders.first { $0.id == id }?.name ?? "すべて"
        }
    }

    /// すべて, 未分類, or a folder. Every one but すべて takes dropped meetings.
    @ViewBuilder
    private func scopeChip(_ target: MeetingScope, title: String) -> some View {
        let count = library.items.filter { library.folders.contains($0.id, in: target) }.count
        let folderID: MeetingFolders.Folder.ID? = if case .folder(let id) = target { id } else { nil }
        let isChosen = selection.scope == target
        let isNaming = folderID != nil && renaming == folderID
        let chip = Chip(isChosen: isChosen || isNaming, isDropTarget: dropTarget == target) {
            if isNaming {
                NameField("フォルダ名", text: $nameDraft, submit: { commitRename(); focus = .folders },
                          cancel: { renaming = nil; focus = .folders }, leave: commitRename)
                    .type(.body, strong: true).foregroundStyle(Theme.ink)
                    .frame(width: 140)
            } else {
                HStack(spacing: Space.s) {
                    Text(title).type(.body, strong: isChosen).foregroundStyle(isChosen ? Theme.ink : Theme.secondaryInk).lineLimit(1)
                    if isChosen, count > 0 { Text("\(count)").type(.caption, digits: true).foregroundStyle(Theme.faintInk) }
                }
            }
        } onClick: {
            selection.choose(target)
            focus = .folders
        }
        .focusRing(showsFocus(.folders) && isChosen, radius: Radius.pill)
        .help("\(title)、会議 \(count) 件")
        .rowAccessibility(label: "\(title)、会議 \(count) 件", isSelected: isChosen, isEditing: isNaming) { selection.choose(target) }
        .contextMenu {
            if let folderID {
                Button("名前を変更") { startRenaming(folderID) }
                Button("フォルダを削除…") { deleting = library.folders.folders.first { $0.id == folderID } }
                Divider()
            }
            Button("新しいフォルダ") { startCreating(moving: []) }
        }
        if target == .all {
            chip
        } else {
            chip.dropDestination(for: String.self) { dropped, _ in
                file(MeetingDrag.ids(in: dropped, known: Set(library.items.map(\.id))), in: target)
            } isTargeted: { targeted in
                if targeted { dropTarget = target } else if dropTarget == target { dropTarget = nil }
            }
        }
    }

    private func meetingRow(_ item: MeetingLibrary.Item) -> some View {
        let title = item.record.title ?? "題名のない会議"
        let time = meetingTime(item.record.startedAt)
        let stage = library.stage(of: item)
        let state = stage.map(stageLabel)
        let folder = selection.scope == .all ? library.folders.folder(of: item.id)?.name : nil
        let participants = library.participants[item.id]
        let length = item.record.endedAt.map { durationLabel($0.timeIntervalSince(item.record.startedAt)) }
        let isSelected = selection.meetings.contains(item.id)
        return MeetingRow(isSelected: isSelected,
                          isFocused: showsFocus(.meetings) && isSelected && (selection.lead ?? item.id) == item.id) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text(time).type(.body, digits: true).foregroundStyle(Theme.faintInk)
                    .frame(width: TextRole.body.size(textSize) * 4.4, alignment: .leading)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).type(.reading, strong: item.record.title != nil)
                        .foregroundStyle(item.record.title == nil ? Theme.secondaryInk : Theme.ink).lineLimit(1)
                    HStack(alignment: .firstTextBaseline, spacing: Space.m) {
                        if let line = state ?? participants {
                            HStack(spacing: Space.s) {
                                if stage == .recording { RecordingDot() }
                                Text(line).foregroundStyle(Theme.secondaryInk)
                            }
                        }
                        if offersRetry(stage), item.audioSize != nil {
                            Button { library.retranscribe(item) } label: { Text(Notice.Action.retranscribe.label).underline() }
                                .buttonStyle(.plain).foregroundStyle(Theme.ink).layoutPriority(1)
                        }
                        if let folder {
                            HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                                Image(systemName: "folder").type(.caption)
                                Text(folder)
                            }
                            .foregroundStyle(Theme.faintInk).layoutPriority(1)
                        }
                    }
                    .type(.body).lineLimit(1)
                }
                Spacer(minLength: Space.xl)
                if let length { Text(length).type(.caption, digits: true).foregroundStyle(Theme.faintInk).fixedSize() }
            }
        } onClick: {
            let flags = NSEvent.modifierFlags
            if flags.contains(.shift) {
                selection.click(item.id, .extend, order: order)
            } else if flags.contains(.command) {
                selection.click(item.id, .toggle, order: order)
            } else {
                selection.open(item.id, visible: order)
            }
            focus = .meetings
        }
        .id(item.id)
        .rowAccessibility(label: [title, time, length, state ?? participants, folder].compactMap { $0 }.joined(separator: "、"), isSelected: isSelected) {
            selection.open(item.id, visible: order)
        }
        .accessibilityActions {
            if offersRetry(stage), item.audioSize != nil { Button(Notice.Action.retranscribe.label) { library.retranscribe(item) } }
        }
        .draggable(MeetingDrag.payload(selection.targets(for: item.id)))
        .contextMenu {
            MeetingActions(item: item, library: library) { rename(item.id) }
            Divider()
            let targets = selection.targets(for: item.id)
            MoveMenu(library: library, meetings: targets) { startCreating(moving: targets) }
            Divider()
            DeleteButtons(library: library, meetings: targets, ask: delete)
        }
    }

    /// Only what is out of the ordinary; a finished meeting says nothing.
    private func stageLabel(_ stage: MeetingLibrary.Stage) -> String {
        switch stage {
        case .recording: "録音中"
        case .waiting: "清書を待っています"
        case .transcribing(_, 0): "清書しています…"
        case .transcribing(let done, let total): "清書しています… \(done)/\(total)"
        case .interrupted: "清書が途中で止まっています"
        case .failed: "清書できませんでした"
        case .notTranscribed: "まだ清書していません"
        }
    }

    /// Something went wrong, so the way out is right there. A meeting recorded without a model says
    /// only that it has no text, since there may be many.
    private func offersRetry(_ stage: MeetingLibrary.Stage?) -> Bool { stage == .interrupted || stage == .failed }

    /// Files dropped meetings in `target`.
    private func file(_ meetings: [String], in target: MeetingScope) -> Bool {
        guard !meetings.isEmpty else { return false }
        let folder: MeetingFolders.Folder.ID? = if case .folder(let id) = target { id } else { nil }
        library.updateFolders { folders in
            for id in meetings { folders.move(id, to: folder) }
        }
        return true
    }

    /// Makes a folder named 新しいフォルダ, files `meetings` in it, and starts naming it.
    private func startCreating(moving meetings: [String]) {
        var created: MeetingFolders.Folder.ID?
        library.updateFolders { folders in
            let id = folders.create(named: "")
            for meeting in meetings { folders.move(meeting, to: id) }
            created = id
        }
        if let created { startRenaming(created) }
    }

    private func startRenaming(_ id: MeetingFolders.Folder.ID) {
        commitRename()
        nameBefore = library.folders.folders.first { $0.id == id }?.name ?? ""
        nameDraft = nameBefore
        renaming = id
    }

    /// A blank name keeps the old one.
    private func commitRename() {
        guard let id = renaming else { return }
        renaming = nil
        if nameDraft != nameBefore { library.updateFolders { $0.rename(id, to: nameDraft) } }
    }

    private func renameSelectedFolder() -> KeyPress.Result {
        guard case .folder(let id) = selection.scope else { return .ignored }
        startRenaming(id)
        return .handled
    }

    private func deleteFolder(_ id: MeetingFolders.Folder.ID) {
        library.updateFolders { $0.delete(id) }
        if selection.scope == .folder(id) { selection.choose(.all) }
    }
}

/// What can be done with one meeting, for the right-click menu and the meeting's own page.
struct MeetingActions: View {
    let item: MeetingLibrary.Item
    @ObservedObject var library: MeetingLibrary
    let rename: () -> Void

    var body: some View {
        Button("題名を変更", action: rename)
        RetranscribeButton(item: item, library: library)
        Button("Finder で表示") { NSWorkspace.shared.activateFileViewerSelecting([item.folder]) }
    }
}

/// With the reason under it when the audio is not here.
struct RetranscribeButton: View {
    let item: MeetingLibrary.Item?
    @ObservedObject var library: MeetingLibrary

    var body: some View {
        let isReady = item.map { library.isSettled($0) && library.activity[$0.id] == nil } ?? false
        let hasAudio = item?.audioSize != nil
        Button("清書し直す") { if let item { library.retranscribe(item) } }.disabled(!isReady || !hasAudio)
        if let item, item.hasMutedTime, hasAudio {
            Button("ミュート中も含めて清書し直す") { library.retranscribe(item, includeMuted: true) }.disabled(!isReady)
            Text("ミュートしていた間の声は、録音にだけ残っています")
        }
        if isReady, !hasAudio, let item {
            Text(library.recorder(of: item).isCopy ? "清書し直せるのは、録音した Mac だけです" : "音声がないので、清書し直せません")
        }
    }
}

/// 「フォルダに移動」 and 「フォルダから外す」, for the right-click menu and the menu bar.
struct MoveMenu: View {
    @ObservedObject var library: MeetingLibrary
    let meetings: [String]
    var createFolder: (() -> Void)?

    var body: some View {
        let current = Set(meetings.map { library.folders.folder(of: $0)?.id })
        Menu(meetings.count > 1 ? "\(meetings.count) 件をフォルダに移動" : "フォルダに移動") {
            ForEach(library.folders.folders) { folder in
                Button(folder.name) { move(to: folder.id) }.disabled(current == [folder.id])
            }
            if let createFolder {
                if !library.folders.folders.isEmpty { Divider() }
                Button("新しいフォルダ", action: createFolder)
            }
        }
        .disabled(meetings.isEmpty)
        Button("フォルダから外す") { move(to: nil) }.disabled(meetings.isEmpty || current == [nil])
    }

    private func move(to folder: MeetingFolders.Folder.ID?) {
        library.updateFolders { folders in meetings.forEach { folders.move($0, to: folder) } }
    }
}

private extension View {
    /// Reads a row as one selectable button. While its name is being typed the field speaks for itself.
    @ViewBuilder
    func rowAccessibility(label: String, isSelected: Bool, isEditing: Bool = false, choose: @escaping () -> Void) -> some View {
        if isEditing {
            self
        } else {
            accessibilityElement(children: .ignore)
                .accessibilityLabel(label)
                .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
                .accessibilityAction(.default, choose)
        }
    }
}

/// A row as wide as the column, with its fill reaching a little outside it.
struct MeetingRow<Content: View>: View {
    let isSelected: Bool
    let isFocused: Bool
    var padding = Space.m
    @ViewBuilder let content: Content
    let onClick: () -> Void
    @State private var hovering = false

    var body: some View {
        content
            .padding(.horizontal, Space.l).padding(.vertical, padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
                .fill(isSelected ? Theme.fill : hovering ? Theme.hover : .clear))
            .focusRing(isFocused, radius: Radius.row, inset: 4)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .onTapGesture(perform: onClick)
            .padding(.horizontal, -Space.l)
    }
}

private struct Chip<Content: View>: View {
    let isChosen: Bool
    let isDropTarget: Bool
    @ViewBuilder let content: Content
    let onClick: () -> Void
    @State private var hovering = false

    var body: some View {
        content
            .padding(.horizontal, Space.m).frame(minHeight: 28)
            .background(Capsule().fill(isChosen || isDropTarget ? Theme.fill : hovering ? Theme.hover : .clear))
            .overlay(Capsule().strokeBorder(isDropTarget ? Theme.accent : .clear, lineWidth: 1.5))
            .contentShape(Capsule())
            .onHover { hovering = $0 }
            .onTapGesture(perform: onClick)
    }
}

extension EnvironmentValues {
    /// Stands in for today, so that previews of made-up meetings always look the same.
    @Entry var previewToday: Date?
}
