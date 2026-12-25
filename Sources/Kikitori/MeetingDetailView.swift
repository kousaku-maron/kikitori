import AppKit
import MeetingCore
import SpeakerCues
import SwiftUI

/// One meeting as a page: its title, when it was and who spoke, and the conversation.
/// Esc and ⌘[ go back to the list.
struct MeetingDetailView: View {
    let item: MeetingLibrary.Item
    @ObservedObject var library: MeetingLibrary
    let request: DetailRequest?
    /// The line to open at, as `lineStart` of one of its segments.
    let place: String?
    let player: VoicePlayer?
    /// What floats over the end of the page.
    let bottomInset: CGFloat
    /// The dictionary that a word of the transcript can be added to.
    let terms: TermBook?
    let close: () -> Void
    /// Asks before it deletes.
    let delete: (Deletion) -> Void
    @State private var transcript: Transcript?
    /// Read again with every new `transcript`.
    @State private var cues: [SpeakerCue]
    /// The others that the call showed.
    @State private var inCall: [String]
    /// The revision that the three above are from.
    @State private var shown: Int?
    @State private var titleEdits = 0
    @State private var speakerEdits = 0
    @State private var namesTyped = 0
    @State private var keysClaimed = false

    init(item: MeetingLibrary.Item, library: MeetingLibrary, request: DetailRequest? = nil, place: String? = nil, bottomInset: CGFloat = Space.xxl,
         player: VoicePlayer? = nil, terms: TermBook? = nil,
         delete: @escaping (Deletion) -> Void = { _ in }, close: @escaping () -> Void = {}) {
        self.item = item
        self.library = library
        self.request = request
        self.place = place
        self.player = player
        self.bottomInset = bottomInset
        self.terms = terms
        self.close = close
        self.delete = delete
        _transcript = State(initialValue: library.transcript(of: item))
        _cues = State(initialValue: library.speakerCues(of: item))
        _inCall = State(initialValue: library.callParticipants(of: item))
        _shown = State(initialValue: library.revisions[item.id])
    }

    var body: some View {
        Group {
            if let transcript, !transcript.visibleSegments.isEmpty {
                TranscriptList(segments: transcript.visibleSegments, cues: cues, sound: MeetingSound(of: item, player: player), takesFocus: request == nil, focusRequest: namesTyped, place: place, bottomInset: bottomInset,
                               adding: terms.map { TermAdding(book: $0, canRetranscribe: { library.canRetranscribe(item) }, retranscribe: { library.retranscribe(item) }) }) { header }
            } else {
                VStack(spacing: 0) {
                    header.column()
                    EmptyPage(title: item.record.state == .interrupted ? "清書が途中で止まっています" : "文字起こしがありません",
                              text: !isReady ? "清書が終わると、ここに会話が並びます。"
                                  : item.audioSize == nil ? library.withoutAudio(item) : "音声は残っています。清書すると、ここに会話が並びます。") {
                        if isReady, item.audioSize != nil {
                            Button("清書する") { library.retranscribe(item) }.buttonStyle(SurfaceButtonStyle(kind: .strong))
                        }
                    }
                    .padding(.bottom, bottomInset)
                }
            }
        }
        .onPreferenceChange(SpaceKeyClaim.self) { claimed in MainActor.assumeIsolated { keysClaimed = claimed } }
        .modifier(BackToList(hasEscapeKey: !keysClaimed, close: close))
        .toolbar {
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
        .onChange(of: library.revisions[item.id]) { if !keysClaimed { readAgain() } }
        // What came while a name was being typed.
        .onChange(of: keysClaimed) { _, claimed in if !claimed, shown != library.revisions[item.id] { readAgain() } }
        .onChange(of: transcript) { cues = library.speakerCues(of: item) }
    }

    private func readAgain() {
        shown = library.revisions[item.id]
        transcript = library.transcript(of: item)
        inCall = library.callParticipants(of: item)
        cues = library.speakerCues(of: item)
    }

    private var header: some View {
        let recorder = library.recorder(of: item)
        return VStack(alignment: .leading, spacing: Space.s) {
            InlineTitle(item.record.displayTitle, role: .title, editRequest: titleEdits, finished: { namesTyped += 1 }) { library.rename(item, to: $0) }
            Flow(spacing: Space.l) {
                Text(meetingDate(item.record.startedAt)).type(.body, digits: true).foregroundStyle(Theme.faintInk)
                if let ended = item.record.endedAt {
                    Text(durationLabel(ended.timeIntervalSince(item.record.startedAt))).type(.body, digits: true).foregroundStyle(Theme.faintInk)
                }
                if let label = recorder.label {
                    Text(label).type(.body).foregroundStyle(Theme.faintInk)
                }
                if library.isSettled(item), !recorder.isCopy {
                    Text(item.audioSize.map { "音声 \(sizeLabel($0))" } ?? "音声なし").type(.body, digits: true).foregroundStyle(Theme.faintInk)
                }
                let names = Transcript.names(of: transcript, inCall: inCall)
                ForEach(names, id: \.self) { name in
                    if isReady {
                        InlineTitle(name, role: .body, strong: false, editRequest: name == names.first ? speakerEdits : 0,
                                    subject: "「\(name)」の名前", fieldWidth: 180, finished: { namesTyped += 1 }) {
                            transcript = library.renameSpeaker(name, to: $0, in: item, shown: .init(transcript: transcript, inCall: inCall))
                            inCall = library.callParticipants(of: item)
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
        case .waiting:
            Text("前の会議の清書が終わったら、清書を始めます").type(.body).foregroundStyle(Theme.secondaryInk)
        case .transcribing(let done, let total):
            HStack(spacing: Space.m) {
                Text(total == 0 ? "清書を始めています…" : "清書しています… \(done)/\(total)").type(.body, digits: true).foregroundStyle(Theme.secondaryInk)
                ProgressLine(done: done, total: total).frame(width: 160)
            }
        case .exporting:
            Text("書き出しています…").type(.body).foregroundStyle(Theme.secondaryInk)
        case nil:
            if let notice = library.messages[item.id] ?? unfinished {
                NoticeBanner(notice: notice, act: { if $0 == .transcribe || $0 == .retranscribe { library.retranscribe(item) } })
                    .padding(.top, Space.s)
            }
        }
    }

    /// What the text still lacks, and the way to get it.
    private var unfinished: Notice? {
        // Without a transcript, the empty page says it.
        guard let transcript, !transcript.visibleSegments.isEmpty else { return nil }
        let title: String
        switch library.stage(of: item) {
        case .interrupted: title = "清書が途中で止まっています"
        case .failed, .notTranscribed: title = "まだ清書していません"
        case nil where !transcript.missing.isEmpty: title = "清書できなかった区間が \(transcript.missing.count) か所あります"
        case nil, .recording, .waiting, .transcribing: return nil
        }
        return item.audioSize == nil
            ? Notice(title: title, text: library.withoutAudio(item))
            : Notice(title: title, text: "音声は残っています。", action: transcript.pass == .live ? .transcribe : .retranscribe)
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
        if item.audioSize == nil { Text(library.recorder(of: item).isCopy ? "m4a にできるのは、録音した Mac だけです" : "音声がないので、m4a にはできません") }
    }
}
