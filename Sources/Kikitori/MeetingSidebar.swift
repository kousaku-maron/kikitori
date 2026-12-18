import SwiftUI

enum SidebarItem: Hashable {
    case scope(MeetingScope)
    case meeting(String)
}

/// The 録音 button, the folders, and the meetings in the chosen folder. Meetings are dragged onto a
/// folder (or 未分類) to file them.
struct MeetingSidebar: View {
    @ObservedObject var library: MeetingLibrary
    @Binding var selection: SidebarItem?
    @Binding var scope: MeetingScope
    let record: () -> Void
    @State private var naming: Naming?
    @State private var nameDraft = ""
    @State private var dropTarget: MeetingScope?

    private enum Naming {
        /// Creates a folder, then files the meeting in it if one is given.
        case create(moving: String?)
        case rename(MeetingFolders.Folder.ID)
    }

    var body: some View {
        List(selection: $selection) {
            Section {
                scopeRow(.all, title: "すべての会議", icon: "tray.full")
                scopeRow(.unfiled, title: "未分類", icon: "tray")
                ForEach(library.folders.folders) { folder in
                    scopeRow(.folder(folder.id), title: folder.name, icon: "folder")
                        .contextMenu {
                            Button("名前を変更…") { startNaming(.rename(folder.id), draft: folder.name) }
                            Button("フォルダを削除") { delete(folder.id) }
                            Divider()
                            Button("新しいフォルダ…") { startNaming(.create(moving: nil)) }
                        }
                }
            } header: {
                HStack {
                    Eyebrow(text: "フォルダ")
                    Spacer()
                    Button { startNaming(.create(moving: nil)) } label: {
                        Image(systemName: "plus").font(.system(size: 11, weight: .regular)).foregroundStyle(Theme.faintInk)
                    }
                        .buttonStyle(.borderless)
                        .help("新しいフォルダ")
                }
            }
            Section {
                ForEach(visibleItems) { item in
                    meetingRow(item)
                        .tag(SidebarItem.meeting(item.id))
                        .draggable(item.id)
                        .contextMenu { moveMenu(for: item.id) }
                }
            } header: {
                Eyebrow(text: scopeTitle)
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.surface)
        .navigationSplitViewColumnWidth(min: 200, ideal: 240)
        .safeAreaInset(edge: .top) {
            RecordButton(action: record).padding(.horizontal, Space.m).padding(.top, Space.s).padding(.bottom, Space.xs)
        }
        .safeAreaInset(edge: .bottom) {
            if let error = library.folderError {
                Text(error).font(.caption).foregroundStyle(Theme.warning).padding(8)
            }
        }
        .alert(namingTitle, isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("名前", text: $nameDraft)
            Button("キャンセル", role: .cancel) {}
            Button("OK") { commitNaming() }
        }
        .onChange(of: selection) { _, new in
            if case .scope(let chosen) = new { scope = chosen }
        }
    }

    private var visibleItems: [MeetingLibrary.Item] {
        library.items.filter { library.folders.contains($0.id, in: scope) }
    }

    private var scopeTitle: String {
        switch scope {
        case .all: "すべての会議"
        case .unfiled: "未分類"
        case .folder(let id): library.folders.folders.first { $0.id == id }?.name ?? "すべての会議"
        }
    }

    private var namingTitle: String {
        if case .rename = naming { "フォルダの名前を変更" } else { "新しいフォルダ" }
    }

    /// A folder, すべての会議, or 未分類. The chosen one stays bold while a meeting is open.
    /// Every row but すべての会議 takes dropped meetings.
    @ViewBuilder
    private func scopeRow(_ target: MeetingScope, title: String, icon: String) -> some View {
        let count = library.items.filter { library.folders.contains($0.id, in: target) }.count
        let row = Label {
            Text(title).foregroundStyle(Theme.ink)
        } icon: {
            Image(systemName: icon).font(.system(size: 12, weight: .light))
                .symbolRenderingMode(.hierarchical).foregroundStyle(Theme.secondaryInk)
        }
            .fontWeight(scope == target ? .semibold : .regular)
            .badge(count)
            .tag(SidebarItem.scope(target))
            .contextMenu { Button("新しいフォルダ…") { startNaming(.create(moving: nil)) } }
            .listRowBackground(dropTarget == target ? RoundedRectangle(cornerRadius: Radius.control).fill(.tint.opacity(0.25)) : nil)
        if target == .all {
            row
        } else {
            row.dropDestination(for: String.self) { ids, _ in
                file(ids, in: target)
            } isTargeted: { targeted in
                if targeted { dropTarget = target } else if dropTarget == target { dropTarget = nil }
            }
        }
    }

    private func meetingRow(_ item: MeetingLibrary.Item) -> some View {
        let folderName = scope == .all ? library.folders.folder(of: item.id)?.name : nil
        let length = item.record.endedAt.map { durationLabel($0.timeIntervalSince(item.record.startedAt)) }
        return VStack(alignment: .leading, spacing: 3) {
            Text(meetingDate(item.record.startedAt))
                .font(.system(size: 13, weight: .medium)).monospacedDigit().foregroundStyle(Theme.ink)
            Text([length, stateLabel(item.record.state), folderName].compactMap { $0 }.joined(separator: " · "))
                .font(.system(size: 11)).monospacedDigit().foregroundStyle(Theme.faintInk)
        }
        .padding(.vertical, 3)
    }

    @ViewBuilder
    private func moveMenu(for meetingID: String) -> some View {
        let current = library.folders.folder(of: meetingID)?.id
        Menu("フォルダに移動") {
            ForEach(library.folders.folders) { folder in
                Button(folder.name) { library.updateFolders { $0.move(meetingID, to: folder.id) } }
                    .disabled(folder.id == current)
            }
            if !library.folders.folders.isEmpty { Divider() }
            Button("新しいフォルダ…") { startNaming(.create(moving: meetingID)) }
        }
        Button("フォルダから外す") { library.updateFolders { $0.move(meetingID, to: nil) } }
            .disabled(current == nil)
    }

    /// Files dropped meeting ids in `target`. Ignores text that is not a meeting id.
    private func file(_ ids: [String], in target: MeetingScope) -> Bool {
        let known = Set(library.items.map(\.id))
        let meetings = ids.filter(known.contains)
        guard !meetings.isEmpty else { return false }
        let folder: MeetingFolders.Folder.ID? = if case .folder(let id) = target { id } else { nil }
        library.updateFolders { folders in
            for id in meetings { folders.move(id, to: folder) }
        }
        return true
    }

    private func delete(_ id: MeetingFolders.Folder.ID) {
        library.updateFolders { $0.delete(id) }
        if scope == .folder(id) { scope = .all }
        if selection == .scope(.folder(id)) { selection = .scope(.all) }
    }

    private func startNaming(_ action: Naming, draft: String = "") {
        nameDraft = draft
        naming = action
    }

    private func commitNaming() {
        switch naming {
        case .create(let meetingID):
            library.updateFolders { folders in
                let id = folders.create(named: nameDraft)
                if let meetingID { folders.move(meetingID, to: id) }
            }
        case .rename(let id):
            library.updateFolders { $0.rename(id, to: nameDraft) }
        case nil:
            break
        }
        naming = nil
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
