import AppKit
import SwiftUI

/// The 録音 button, the folders, and the meetings in the chosen folder.
/// Meetings are selected with click, ⌘-click, and ⇧-click, and dragged onto a folder (or
/// 未分類) to file them. Folders are named in place. Keys: ⌘N new folder, Return rename the
/// selected folder, ⌘⌫ delete it, ↑↓ move through the meetings.
struct MeetingSidebar: View {
    @ObservedObject var library: MeetingLibrary
    @Binding var selection: SidebarSelection
    let record: () -> Void
    @State private var renaming: MeetingFolders.Folder.ID?
    @State private var nameDraft: String
    @State private var dropTarget: MeetingScope?
    @State private var deleting: MeetingFolders.Folder?
    @FocusState private var nameFieldFocused: Bool
    @FocusState private var listFocused: Bool

    init(library: MeetingLibrary, selection: Binding<SidebarSelection>, record: @escaping () -> Void,
         renaming: MeetingFolders.Folder.ID? = nil) {
        self.library = library
        _selection = selection
        self.record = record
        _renaming = State(initialValue: renaming)
        _nameDraft = State(initialValue: renaming.flatMap { id in library.folders.folders.first { $0.id == id }?.name } ?? "")
    }

    var body: some View {
        VStack(spacing: 0) {
            RecordButton(action: record, shortcutEnabled: renaming == nil)
                .padding(.horizontal, Space.m).padding(.top, Space.m).padding(.bottom, Space.l)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    header("フォルダ") {
                        Button { startCreating(moving: []) } label: { Image(systemName: "plus").font(Typography.icon) }
                            .buttonStyle(SurfaceButtonStyle(kind: .plain))
                            .keyboardShortcut("n", modifiers: .command)
                            .help("新しいフォルダ（⌘N）")
                    }
                    scopeRow(.all, title: "すべての会議", icon: "tray.full")
                    scopeRow(.unfiled, title: "未分類", icon: "tray")
                    ForEach(library.folders.folders) { folder in
                        scopeRow(.folder(folder.id), title: folder.name, icon: "folder")
                    }
                    header(scopeTitle) { EmptyView() }.padding(.top, Space.l)
                    ForEach(visibleItems) { item in
                        meetingRow(item)
                    }
                }
                .padding(.horizontal, Space.s).padding(.bottom, Space.l)
            }
            if let error = library.folderError {
                Text(error).font(Typography.caption).foregroundStyle(Theme.record)
                    .padding(Space.m).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(Theme.surface)
        .navigationSplitViewColumnWidth(min: 220, ideal: 248)
        .focusable()
        .focused($listFocused)
        .focusEffectDisabled()
        .onKeyPress(.return) { renaming == nil ? renameSelectedFolder() : .ignored }
        .onKeyPress(.upArrow) { step(-1) }
        .onKeyPress(.downArrow) { step(1) }
        .onKeyPress(keys: [.delete]) { press in
            guard press.modifiers.contains(.command), renaming == nil, case .folder(let id) = selection.scope,
                  selection.isScopeSelected, let folder = library.folders.folders.first(where: { $0.id == id })
            else { return .ignored }
            deleting = folder
            return .handled
        }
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
        .padding(.horizontal, Space.s).frame(height: Size.row)
    }

    /// すべての会議, 未分類, or a folder, with its meeting count. Every row but すべての会議 takes
    /// dropped meetings.
    @ViewBuilder
    private func scopeRow(_ target: MeetingScope, title: String, icon: String) -> some View {
        let count = library.items.filter { library.folders.contains($0.id, in: target) }.count
        let folderID: MeetingFolders.Folder.ID? = if case .folder(let id) = target { id } else { nil }
        let row = SidebarRow(isSelected: selection.scope == target && selection.isScopeSelected,
                             isDropTarget: dropTarget == target) {
            HStack(spacing: Space.s) {
                Image(systemName: icon).font(Typography.icon).foregroundStyle(Theme.faintInk).frame(width: 16)
                if let folderID, renaming == folderID {
                    TextField("フォルダ名", text: $nameDraft)
                        .textFieldStyle(.plain).font(Typography.body).foregroundStyle(Theme.ink)
                        .focused($nameFieldFocused)
                        .onSubmit(commitRename)
                        .onExitCommand { renaming = nil }
                        .onAppear { nameFieldFocused = true }
                } else {
                    Text(title).font(Typography.body).foregroundStyle(Theme.ink).lineLimit(1)
                }
                Spacer(minLength: Space.s)
                if count > 0 { Text("\(count)").font(Typography.captionMono).foregroundStyle(Theme.faintInk) }
            }
            .frame(height: Size.row)
        } onClick: {
            selection.choose(target)
            listFocused = true
        }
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
        return SidebarRow(isSelected: selection.meetings.contains(item.id), isDropTarget: false) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.record.displayTitle).font(Typography.body).foregroundStyle(Theme.ink).lineLimit(1)
                Text([date, length, stateLabel(item.record.state), folderName].compactMap { $0 }.joined(separator: " · "))
                    .font(Typography.captionMono).foregroundStyle(Theme.faintInk).lineLimit(1)
            }
            .padding(.vertical, Space.s)
        } onClick: {
            let flags = NSEvent.modifierFlags
            let click: SidebarSelection.Click = flags.contains(.shift) ? .extend : flags.contains(.command) ? .toggle : .replace
            selection.click(item.id, click, order: visibleItems.map(\.id))
            listFocused = true
        }
        .draggable(MeetingDrag.payload(selection.targets(for: item.id)))
        .contextMenu {
            Button("清書し直す") { Task { await library.retranscribe(item) } }
                .disabled(!library.isSettled(item) || library.activity[item.id] != nil)
            Button("Finder で表示") { NSWorkspace.shared.activateFileViewerSelecting([item.folder]) }
            Divider()
            moveMenu(for: selection.targets(for: item.id))
        }
    }

    @ViewBuilder
    private func moveMenu(for meetings: [String]) -> some View {
        let current = Set(meetings.map { library.folders.folder(of: $0)?.id })
        Menu(meetings.count > 1 ? "\(meetings.count) 件をフォルダに移動" : "フォルダに移動") {
            ForEach(library.folders.folders) { folder in
                Button(folder.name) { library.updateFolders { f in meetings.forEach { f.move($0, to: folder.id) } } }
                    .disabled(current == [folder.id])
            }
            if !library.folders.folders.isEmpty { Divider() }
            Button("新しいフォルダ") { startCreating(moving: meetings) }
        }
        Button("フォルダから外す") { library.updateFolders { f in meetings.forEach { f.move($0, to: nil) } } }
            .disabled(current == [nil])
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
        guard case .folder(let id) = selection.scope, selection.isScopeSelected else { return .ignored }
        startRenaming(id)
        return .handled
    }

    private func step(_ offset: Int) -> KeyPress.Result {
        guard renaming == nil else { return .ignored }
        selection.step(offset, order: visibleItems.map(\.id))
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

/// A sidebar row: a quiet surface when hovered, a stronger one when selected.
private struct SidebarRow<Content: View>: View {
    let isSelected: Bool
    let isDropTarget: Bool
    @ViewBuilder let content: Content
    let onClick: () -> Void
    @State private var hovering = false

    var body: some View {
        content
            .padding(.horizontal, Space.s)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(fill))
            .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                .strokeBorder(isDropTarget ? Theme.accent : Color.clear))
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .onTapGesture(perform: onClick)
    }

    private var fill: Color {
        isSelected ? Theme.selected : hovering ? Theme.control : .clear
    }
}
