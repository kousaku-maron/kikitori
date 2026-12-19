import AppKit
import SwiftUI

/// One meeting as a page: its title, when it was and who spoke, and the conversation.
/// Esc and ⌘[ go back to the list.
struct MeetingDetailView: View {
    let item: MeetingLibrary.Item
    @ObservedObject var library: MeetingLibrary
    let request: DetailRequest?
    let close: () -> Void
    /// Asks before it deletes.
    let delete: (Deletion) -> Void
    @State private var transcript: Transcript?
    @State private var titleEdits = 0
    @State private var speakerEdits = 0
    @State private var keysClaimed = false

    init(item: MeetingLibrary.Item, library: MeetingLibrary, request: DetailRequest? = nil, delete: @escaping (Deletion) -> Void = { _ in },
         close: @escaping () -> Void = {}) {
        self.item = item
        self.library = library
        self.request = request
        self.close = close
        self.delete = delete
        _transcript = State(initialValue: library.transcript(of: item))
    }

    var body: some View {
        Group {
            if let transcript, !transcript.visibleSegments.isEmpty {
                TranscriptList(segments: transcript.visibleSegments, takesFocus: request == nil) { header }
            } else {
                VStack(spacing: 0) {
                    header.column()
                    EmptyPage(title: item.record.state == .interrupted ? "清書が途中で止まっています" : "文字起こしがありません",
                              text: !library.isSettled(item) ? "録音中か、清書中です。"
                                  : item.audioSize == nil ? "音声はもうないので、清書はできません。" : "音声は残っています。清書すると、ここに会話が並びます。") {
                        if isReady, item.audioSize != nil {
                            Button("清書する") { Task { await library.retranscribe(item) } }.buttonStyle(SurfaceButtonStyle(kind: .strong))
                        }
                    }
                }
            }
        }
        .onPreferenceChange(SpaceKeyClaim.self) { claimed in MainActor.assumeIsolated { keysClaimed = claimed } }
        .background {
            // While a name is being typed, Esc puts the old one back instead.
            Button("会議の一覧に戻る", action: close).keyboardShortcut(keysClaimed ? nil : KeyboardShortcut(.escape, modifiers: []))
                .opacity(0).accessibilityHidden(true).focusable(false)
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button(action: close) { Label("会議", systemImage: "chevron.left") }
                    .keyboardShortcut("[", modifiers: .command).help("会議の一覧に戻る（esc）")
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    ExportButtons(item: item, library: library)
                } label: {
                    Label("エクスポート", systemImage: "square.and.arrow.up")
                }
                .disabled(!isReady).help("文字起こしや音声をダウンロードに保存（⌘E でマークダウン）")
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    MeetingActions(item: item, library: library) { titleEdits += 1 }
                    Divider()
                    DeleteButtons(library: library, meetings: [item.id], ask: delete)
                } label: {
                    Label("その他の操作", systemImage: "ellipsis")
                }
                .help("題名の変更、清書のやり直し、削除")
            }
            SettingsGear()
        }
        .onChange(of: request, initial: true) { _, request in
            switch request?.field {
            case .title: titleEdits += 1
            case .speaker: speakerEdits += 1
            case nil: break
            }
        }
        .onChange(of: library.activity[item.id]) { _, activity in
            if activity == nil { transcript = library.transcript(of: item) }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            InlineTitle(item.record.displayTitle, role: .title, editRequest: titleEdits) { library.rename(item, to: $0) }
            Flow(spacing: Space.l) {
                Text(meetingDate(item.record.startedAt)).type(.body, digits: true).foregroundStyle(Theme.faintInk)
                if let ended = item.record.endedAt {
                    Text(durationLabel(ended.timeIntervalSince(item.record.startedAt))).type(.body, digits: true).foregroundStyle(Theme.faintInk)
                }
                if library.isSettled(item) {
                    Text(item.audioSize.map { "音声 \(sizeLabel($0))" } ?? "音声なし").type(.body, digits: true).foregroundStyle(Theme.faintInk)
                }
                let names = transcript?.speakerNames ?? []
                ForEach(names, id: \.self) { name in
                    if isReady {
                        InlineTitle(name, role: .body, strong: false, editRequest: name == names.first ? speakerEdits : 0,
                                    subject: "「\(name)」の名前", fieldWidth: 180) {
                            transcript = library.renameSpeaker(name, to: $0, in: item)
                        }
                    } else {
                        Text(name).type(.body).foregroundStyle(Theme.secondaryInk)
                    }
                }
            }
            status
        }
        .padding(.top, Space.l).padding(.bottom, Space.l)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var status: some View {
        switch library.activity[item.id] {
        case .transcribing(let done, let total):
            HStack(spacing: Space.m) {
                Text(total == 0 ? "清書を始めています…" : "清書しています… \(done)/\(total)").type(.body, digits: true).foregroundStyle(Theme.secondaryInk)
                ProgressLine(done: done, total: total).frame(width: 160)
            }
        case .exporting:
            Text("書き出しています…").type(.body).foregroundStyle(Theme.secondaryInk)
        case nil:
            if let notice = library.messages[item.id] ?? interruption {
                NoticeBanner(notice: notice, act: { if $0 == .retranscribe { Task { await library.retranscribe(item) } } })
                    .padding(.top, Space.s)
            }
        }
    }

    private var interruption: Notice? {
        // Without a transcript, the empty page says it.
        guard item.record.state == .interrupted, transcript != nil else { return nil }
        return item.audioSize == nil
            ? Notice(title: "清書が途中で止まっています", text: "音声はもうないので、清書はできません。")
            : Notice(title: "清書が途中で止まっています", text: "音声は残っています。", action: .retranscribe)
    }

    private var isReady: Bool { library.isSettled(item) && library.activity[item.id] == nil }
}

/// The three formats, for the toolbar and the menu bar.
struct ExportButtons: View {
    let item: MeetingLibrary.Item
    @ObservedObject var library: MeetingLibrary
    /// The menu bar's items hold the key; the toolbar's only do the same.
    var hasShortcut = false

    var body: some View {
        ForEach(ExportFormat.allCases) { format in
            Button(format.title) { Task { await library.export(item, as: format) } }
                .keyboardShortcut(hasShortcut && format == .markdown ? KeyboardShortcut("e", modifiers: .command) : nil)
                .disabled(format == .audio && item.audioSize == nil)
        }
        if item.audioSize == nil { Text("音声がないので、m4a にはできません") }
    }
}
