import AppKit
import SwiftUI

/// The 録音 button, the folders, and the meetings in the chosen folder.
/// Meetings are selected with click, ⌘-click, and ⇧-click, and dragged onto a folder (or
/// 未分類) to file them. Folders are named in place.
/// The folders and the meetings are two lists, each one Tab stop. ↑↓ move in a list, → goes to
/// the meetings and ← back to the folders, Return renames, ⇧↑↓ select several meetings, ⌘⌫
/// deletes the folder, ⌘N makes one.
struct MeetingSidebar: View {
    @ObservedObject var library: MeetingLibrary
    @Binding var selection: SidebarSelection
    let record: () -> Void
    /// Starts editing the open meeting's title.
    let renameMeeting: () -> Void
    /// The detail pane is using the space bar, so it must not start a recording.
    let detailClaimsSpace: Bool
    @State private var renaming: MeetingFolders.Folder.ID?
    @State private var nameDraft: String
    @State private var dropTarget: MeetingScope?
    @State private var deleting: MeetingFolders.Folder?
    @FocusState private var nameFieldFocused: Bool
    @FocusState private var listFocus: SidebarList?
    @ObservedObject private var navigation = KeyboardNavigation.shared
    @State private var plusClaimsSpace = false
    @Environment(\.previewsFocus) private var previewsFocus

    init(library: MeetingLibrary, selection: Binding<SidebarSelection>, record: @escaping () -> Void,
         renameMeeting: @escaping () -> Void = {}, detailClaimsSpace: Bool = false,
         renaming: MeetingFolders.Folder.ID? = nil) {
        self.library = library
        _selection = selection
        self.record = record
        self.renameMeeting = renameMeeting
        self.detailClaimsSpace = detailClaimsSpace
        _renaming = State(initialValue: renaming)
        _nameDraft = State(initialValue: renaming.flatMap { id in library.folders.folders.first { $0.id == id }?.name } ?? "")
    }

    var body: some View {
        VStack(spacing: 0) {
            RecordButton(action: record, shortcutEnabled: renaming == nil && !plusClaimsSpace && !detailClaimsSpace)
                .padding(.horizontal, Space.m).padding(.top, Space.m).padding(.bottom, Space.l)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        folderList
                        meetingList
                    }
                    .padding(.horizontal, Space.s).padding(.bottom, Space.l)
                }
                .onChange(of: selection.lead) { _, lead in if let lead { proxy.scrollTo(lead) } }
                .onChange(of: selection.scope) { _, scope in proxy.scrollTo(scope) }
            }
            if let error = library.folderError {
                Text(error).type(.caption).foregroundStyle(Theme.ink)
                    .padding(Space.m).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(Theme.surface)
        .navigationSplitViewColumnWidth(min: 220, ideal: 248)
        .onAppear { if renaming == nil { listFocus = .meetings } }
        .confirmationDialog("フォルダ「\(deleting?.name ?? "")」を削除しますか？",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("削除", role: .destructive) { if let id = deleting?.id { delete(id) } }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("中の会議は未分類に戻ります。会議そのものは消えません。")
        }
        .onChange(of: nameFieldFocused) { _, focused in
            if !focused, renaming != nil { commitRename() }
        }
        .onPreferenceChange(SpaceKeyClaim.self) { claimed in
            MainActor.assumeIsolated { plusClaimsSpace = claimed }
        }
    }

    private var folderList: some View {
        VStack(alignment: .leading, spacing: 2) {
            header("フォルダ") {
                Button { startCreating(moving: []) } label: { Image(systemName: "plus").type(.icon) }
                    .buttonStyle(SurfaceButtonStyle(kind: .plain))
                    .keyboardShortcut("n", modifiers: .command)
                    .help("新しいフォルダ（⌘N）")
                    .accessibilityLabel("新しいフォルダ")
            }
            VStack(alignment: .leading, spacing: 2) {
                scopeRow(.all, title: "すべての会議", icon: "tray.full")
                scopeRow(.unfiled, title: "未分類", icon: "tray")
                ForEach(library.folders.folders) { folder in
                    scopeRow(.folder(folder.id), title: folder.name, icon: "folder")
                }
            }
            .focusable()
            .focused($listFocus, equals: .folders)
            .focusEffectDisabled()
            .onKeyPress(.return) { renaming == nil ? renameSelectedFolder() : .ignored }
            .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                guard renaming == nil else { return .ignored }
                selection.stepScope(press.key == .upArrow ? -1 : 1, order: scopes)
                return .handled
            }
            .onKeyPress(.rightArrow) {
                guard renaming == nil else { return .ignored }
                listFocus = .meetings
                if selection.meetings.isEmpty { selection.step(1, order: visibleItems.map(\.id)) }
                return .handled
            }
            .onKeyPress(keys: [.delete]) { press in
                guard press.modifiers.contains(.command), renaming == nil, case .folder(let id) = selection.scope,
                      let folder = library.folders.folders.first(where: { $0.id == id })
                else { return .ignored }
                deleting = folder
                return .handled
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("フォルダ")
        }
    }

    private var meetingList: some View {
        VStack(alignment: .leading, spacing: 2) {
            header(scopeTitle) { EmptyView() }
            VStack(alignment: .leading, spacing: 2) {
                ForEach(visibleItems) { item in
                    meetingRow(item)
                }
                if visibleItems.isEmpty {
                    Text(library.items.isEmpty ? "録音した会議がここに並びます" : "会議はありません")
                        .type(.body).foregroundStyle(Theme.faintInk).padding(.horizontal, Space.s)
                        .frame(maxWidth: .infinity, minHeight: Size.row, alignment: .leading)
                }
            }
            // With nothing selected there is no row to mark, so mark the list.
            .focusRing(showsFocus(.meetings) && selection.meetings.isEmpty, radius: Radius.row)
            .focusable()
            .focused($listFocus, equals: .meetings)
            .focusEffectDisabled()
            .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                selection.step(press.key == .upArrow ? -1 : 1, order: visibleItems.map(\.id),
                               extending: press.modifiers.contains(.shift))
                return .handled
            }
            .onKeyPress(.leftArrow) {
                listFocus = .folders
                return .handled
            }
            .onKeyPress(.return) {
                guard selection.openMeeting != nil else { return .ignored }
                renameMeeting()
                return .handled
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("会議、\(scopeTitle)")
        }
        .padding(.top, Space.l)
    }

    private var scopes: [MeetingScope] { [.all, .unfiled] + library.folders.folders.map { .folder($0.id) } }

    private func showsFocus(_ list: SidebarList) -> Bool {
        (listFocus == list && navigation.isActive) || (previewsFocus && list == .meetings)
    }

    private var visibleItems: [MeetingLibrary.Item] {
        library.items.filter { library.folders.contains($0.id, in: selection.scope) }
    }

    private var scopeTitle: String {
        switch selection.scope {
        case .all: "すべての会議"
        case .unfiled: "未分類"
        case .folder(let id): library.folders.folders.first { $0.id == id }?.name ?? "すべての会議"
        }
    }

    private func header(_ title: String, @ViewBuilder trailing: () -> some View) -> some View {
        HStack {
            Eyebrow(text: title)
            Spacer()
            trailing()
        }
        .padding(.horizontal, Space.s).frame(minHeight: Size.row)
    }

    /// すべての会議, 未分類, or a folder, with its meeting count. Every row but すべての会議 takes
    /// dropped meetings.
    @ViewBuilder
    private func scopeRow(_ target: MeetingScope, title: String, icon: String) -> some View {
        let count = library.items.filter { library.folders.contains($0.id, in: target) }.count
        let folderID: MeetingFolders.Folder.ID? = if case .folder(let id) = target { id } else { nil }
        let row = SidebarRow(isSelected: selection.scope == target && selection.isScopeSelected,
                             isFocused: showsFocus(.folders) && selection.scope == target,
                             isDropTarget: dropTarget == target) {
            HStack(spacing: Space.s) {
                Image(systemName: icon).type(.icon).foregroundStyle(Theme.faintInk).frame(width: 20)
                if let folderID, renaming == folderID {
                    TextField("フォルダ名", text: $nameDraft)
                        .textFieldStyle(.plain).type(.body).foregroundStyle(Theme.ink)
                        .focused($nameFieldFocused)
                        .onSubmit { commitRename(); listFocus = .folders }
                        .onExitCommand { renaming = nil; listFocus = .folders }
                        .onAppear { nameFieldFocused = true }
                } else {
                    Text(title).type(.body).foregroundStyle(Theme.ink).lineLimit(1)
                }
                Spacer(minLength: Space.s)
                if count > 0 { Text("\(count)").type(.caption, digits: true).foregroundStyle(Theme.faintInk) }
            }
            .frame(minHeight: Size.row)
        } onClick: {
            selection.choose(target)
            listFocus = .folders
        }
        .id(target)
        .rowAccessibility(label: "\(title)、会議 \(count) 件", isSelected: selection.scope == target && selection.isScopeSelected,
                          isEditing: folderID != nil && renaming == folderID) { selection.choose(target) }
        .contextMenu {
            if let folderID {
                Button("名前を変更") { startRenaming(folderID) }
                Button("フォルダを削除…") { deleting = library.folders.folders.first { $0.id == folderID } }
                Divider()
            }
            Button("新しいフォルダ") { startCreating(moving: []) }
        }
        if target == .all {
            row
        } else {
            row.dropDestination(for: String.self) { dropped, _ in
                file(MeetingDrag.ids(in: dropped, known: Set(library.items.map(\.id))), in: target)
            } isTargeted: { targeted in
                if targeted { dropTarget = target } else if dropTarget == target { dropTarget = nil }
            }
        }
    }

    private func meetingRow(_ item: MeetingLibrary.Item) -> some View {
        let folderName = selection.scope == .all ? library.folders.folder(of: item.id)?.name : nil
        let length = item.record.endedAt.map { durationLabel($0.timeIntervalSince(item.record.startedAt)) }
        // A titled meeting shows its date below; an untitled one already has it in the title.
        let date = item.record.title == nil ? nil : meetingDate(item.record.startedAt)
        let details = [date, length, stateLabel(item.record.state), folderName].compactMap { $0 }
        let isSelected = selection.meetings.contains(item.id)
        return SidebarRow(isSelected: isSelected,
                          isFocused: showsFocus(.meetings) && isSelected && (selection.lead ?? item.id) == item.id,
                          isDropTarget: false) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.record.displayTitle).type(.body).foregroundStyle(Theme.ink).lineLimit(1)
                Text(details.joined(separator: " · "))
                    .type(.caption, digits: true).foregroundStyle(Theme.faintInk).lineLimit(1)
            }
            .padding(.vertical, Space.s)
        } onClick: {
            let flags = NSEvent.modifierFlags
            let click: SidebarSelection.Click = flags.contains(.shift) ? .extend : flags.contains(.command) ? .toggle : .replace
            selection.click(item.id, click, order: visibleItems.map(\.id))
            listFocus = .meetings
        }
        .id(item.id)
        .rowAccessibility(label: ([item.record.displayTitle] + details).joined(separator: "、"), isSelected: isSelected) {
            selection.click(item.id, .replace, order: visibleItems.map(\.id))
        }
        .draggable(MeetingDrag.payload(selection.targets(for: item.id)))
        .contextMenu {
            Button("清書し直す") { Task { await library.retranscribe(item) } }
                .disabled(!library.isSettled(item) || library.activity[item.id] != nil)
            Button("Finder で表示") { NSWorkspace.shared.activateFileViewerSelecting([item.folder]) }
            Divider()
            let targets = selection.targets(for: item.id)
            MoveMenu(library: library, meetings: targets) { startCreating(moving: targets) }
        }
    }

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
        nameDraft = library.folders.folders.first { $0.id == id }?.name ?? ""
        renaming = id
    }

    /// A blank name keeps the old one.
    private func commitRename() {
        guard let id = renaming else { return }
        renaming = nil
        library.updateFolders { $0.rename(id, to: nameDraft) }
    }

    private func renameSelectedFolder() -> KeyPress.Result {
        guard case .folder(let id) = selection.scope else { return .ignored }
        startRenaming(id)
        return .handled
    }

    private func delete(_ id: MeetingFolders.Folder.ID) {
        library.updateFolders { $0.delete(id) }
        if selection.scope == .folder(id) { selection.choose(.all) }
    }

    private func stateLabel(_ state: MeetingRecord.State) -> String {
        switch state {
        case .recording: "録音中（または中断）"
        case .transcribing: "清書中"
        case .done: "完了"
        case .interrupted: "中断"
        }
    }
}

private enum SidebarList { case folders, meetings }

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

/// A sidebar row: a quiet surface when hovered, a stronger one when selected.
private struct SidebarRow<Content: View>: View {
    let isSelected: Bool
    let isFocused: Bool
    let isDropTarget: Bool
    @ViewBuilder let content: Content
    let onClick: () -> Void
    @State private var hovering = false

    var body: some View {
        content
            .padding(.horizontal, Space.s)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Radius.row, style: .continuous).fill(fill))
            .overlay(RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
                .strokeBorder(isDropTarget ? Theme.accent : Color.clear))
            .focusRing(isFocused, radius: Radius.row, inset: 4)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .onTapGesture(perform: onClick)
    }

    private var fill: Color {
        isSelected ? Theme.selected : hovering ? Theme.control : .clear
    }
}
