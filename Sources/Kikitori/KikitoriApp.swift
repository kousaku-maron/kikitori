import AppKit
import SwiftUI

@main
struct KikitoriApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        // One window. Scripted runs start from the delegate, so they work even when
        // window restoration brings the app back without a window.
        Window("kikitori", id: "main") {
            MainView(recorder: delegate.recorder, library: delegate.library)
                .frame(minWidth: 640, minHeight: 480)
                .accent(.default)
        }
        Settings {
            SettingsView().accent(.default)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let recorder = Recorder()
    let library = MeetingLibrary()

    func applicationDidFinishLaunching(_ notification: Notification) {
        library.markInterruptedMeetings()
        Task {
            await ScriptedRuns.runIfRequested(library: library)
            await recorder.runScriptedRecordingIfRequested()
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        recorder.prepareToQuit()
        return .terminateNow
    }

    /// Closing the window must not stop a recording.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

/// The meeting list, or the recording screen from 録音 until the final pass ends.
/// When recording ends, the list opens on the new meeting.
struct MainView: View {
    @ObservedObject var recorder: Recorder
    @ObservedObject var library: MeetingLibrary
    @State private var selection: SidebarSelection
    @State private var dismissedNotice: String?
    private let renaming: MeetingFolders.Folder.ID?

    /// `selection` and `renaming` set the opening state, for rendering previews.
    init(recorder: Recorder, library: MeetingLibrary, selection: SidebarSelection = SidebarSelection(),
         renaming: MeetingFolders.Folder.ID? = nil) {
        self.recorder = recorder
        self.library = library
        _selection = State(initialValue: selection)
        self.renaming = renaming
    }

    var body: some View {
        Group {
            if recorder.isIdle {
                NavigationSplitView {
                    MeetingSidebar(library: library, selection: $selection, record: record, renaming: renaming)
                } detail: {
                    VStack(spacing: 0) {
                        ForEach(notices) { NoticeBanner(notice: $0, dismiss: { dismissedNotice = recorder.notice }) }
                        detail
                    }
                    .card()
                }
            } else {
                RecorderScreen(recorder: recorder)
            }
        }
        .background(Theme.canvas)
        .onAppear { library.refresh() }
        .onChange(of: recorder.isIdle) { _, idle in
            library.refresh()
            guard idle, let id = recorder.result?.folder.lastPathComponent else { return }
            let visible = library.items.map(\.id).filter { library.folders.contains($0, in: selection.scope) }
            selection.open(id, visible: visible)
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let id = selection.openMeeting {
            if let item = library.items.first(where: { $0.id == id }) {
                MeetingDetailView(item: item, library: library).id(item.id)
            } else {
                Placeholder(text: "会議が見つかりません")
            }
        } else if selection.meetings.count > 1 {
            Placeholder(text: "\(selection.meetings.count) 件の会議を選んでいます。フォルダへドラッグするか、右クリックで移動できます。")
        } else {
            Placeholder(text: "左の一覧から会議を選ぶか、「録音を始める」を押してください")
        }
    }

    private var notices: [Notice] {
        var notices: [Notice] = []
        if case .failed(let message) = recorder.phase { notices.append(Notice(text: message, tone: .error)) }
        if let notice = recorder.notice, notice != dismissedNotice {
            notices.append(Notice(text: notice, tone: .warning, opensSettings: true, dismissible: true))
        }
        return notices
    }

    private func record() {
        dismissedNotice = nil
        Task { await recorder.toggle() }
    }
}

/// The 録音を始める button, the one place the accent fills. The space bar presses it too,
/// except while a name is being typed.
struct RecordButton: View {
    let action: () -> Void
    var shortcutEnabled = true

    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.s) {
                Circle().fill(Theme.record).frame(width: 8, height: 8)
                Text("録音を始める")
            }
            .frame(maxWidth: .infinity, minHeight: 32)
        }
        .buttonStyle(SurfaceButtonStyle(kind: .accent))
        .keyboardShortcut(shortcutEnabled ? KeyboardShortcut(.space, modifiers: []) : nil)
        .help("録音を始める（スペースキー）")
    }
}

struct MeetingDetailView: View {
    let item: MeetingLibrary.Item
    @ObservedObject var library: MeetingLibrary
    @State private var transcript: Transcript?

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: Space.s) {
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text(meetingTitle(item.record.startedAt)).font(Typography.title).foregroundStyle(Theme.ink)
                    Text(meta).font(Typography.bodyMono).foregroundStyle(Theme.faintInk)
                }
                Spacer(minLength: Space.l)
                switch library.activity[item.id] {
                case .transcribing(let done, let total):
                    VStack(alignment: .trailing, spacing: Space.xs) {
                        Text("清書中 \(done)/\(total)").font(Typography.captionMono).foregroundStyle(Theme.secondaryInk)
                        ProgressLine(done: done, total: total).frame(width: 120)
                    }
                case .exporting:
                    Text("書き出し中…").font(Typography.caption).foregroundStyle(Theme.secondaryInk)
                case nil where item.record.state == .recording || item.record.state == .transcribing:
                    Text("録音中または清書中").font(Typography.caption).foregroundStyle(Theme.secondaryInk)
                case nil:
                    Button("清書し直す") { Task { await library.retranscribe(item); transcript = library.transcript(of: item) } }
                        .buttonStyle(SurfaceButtonStyle(kind: .outline))
                    Button("生データを書き出す") { Task { await library.export(item) } }
                        .buttonStyle(SurfaceButtonStyle(kind: .strong))
                }
                Button("フォルダを開く") { NSWorkspace.shared.open(item.folder) }
                    .buttonStyle(SurfaceButtonStyle(kind: .outline))
                    .help("会議フォルダを Finder で開く")
            }
            .padding(.horizontal, Space.xxl).padding(.top, Space.xl).padding(.bottom, Space.l)
            if let message = library.messages[item.id] {
                Text(message).font(Typography.caption).foregroundStyle(Theme.secondaryInk)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Space.xxl).padding(.bottom, Space.m)
            }
            Rectangle().fill(Theme.hairline).frame(height: 1)
            if let transcript, !transcript.visibleSegments.isEmpty {
                TranscriptList(segments: transcript.visibleSegments)
            } else {
                Placeholder(text: "文字起こしがありません。「清書し直す」で作れます。")
            }
        }
        .onAppear { transcript = library.transcript(of: item) }
    }

    private var meta: String {
        var parts = [meetingDate(item.record.startedAt, withYear: true)]
        if let ended = item.record.endedAt {
            parts.append(durationLabel(ended.timeIntervalSince(item.record.startedAt)))
        }
        return parts.joined(separator: " · ")
    }
}

/// e.g. 「12月18日（金） 10:15 の会議」.
func meetingTitle(_ startedAt: Date) -> String { "\(meetingDate(startedAt)) の会議" }

/// e.g. 「12月18日（金） 10:15」, or with the year: 「2026年12月18日（金） 10:15」.
func meetingDate(_ date: Date, withYear: Bool = false) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "ja_JP")
    formatter.dateFormat = withYear ? "y年M月d日（E） H:mm" : "M月d日（E） H:mm"
    return formatter.string(from: date)
}

/// e.g. 「42分」「1時間5分」.
func durationLabel(_ seconds: TimeInterval) -> String {
    let minutes = Int(seconds / 60)
    return minutes < 1 ? "1分未満" : minutes < 60 ? "\(minutes)分" : "\(minutes / 60)時間\(minutes % 60)分"
}

/// An error or a warning shown in a strip above the content.
struct Notice: Identifiable {
    enum Tone { case warning, error }

    let text: String
    let tone: Tone
    var opensSettings = false
    var dismissible = false
    var id: String { text }
}

struct NoticeBanner: View {
    let notice: Notice
    var dismiss: () -> Void = {}

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
            Circle().fill(notice.tone == .error ? Theme.record : Theme.faintInk).frame(width: 6, height: 6)
            Text(notice.text).font(Typography.body).foregroundStyle(Theme.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Space.s)
            if notice.opensSettings {
                SettingsLink { Text("設定を開く") }.buttonStyle(SurfaceButtonStyle(kind: .outline))
            }
            if notice.dismissible {
                Button(action: dismiss) { Image(systemName: "xmark").font(Typography.icon) }
                    .buttonStyle(SurfaceButtonStyle(kind: .plain)).help("閉じる")
            }
        }
        .padding(.horizontal, Space.l).padding(.vertical, Space.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.control)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.hairline).frame(height: 1) }
    }
}

/// Transcript lines: a small time, the speaker's colored name, then the words. Follows the
/// newest line as lines are added.
struct TranscriptList: View {
    let segments: [TranscriptSegment]

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Space.xl) {
                    ForEach(segments) { segment in
                        SegmentRow(segment: segment).id(segment.id)
                    }
                }
                .frame(maxWidth: 760)
                .padding(.horizontal, Space.xxl).padding(.vertical, Space.xl)
                .frame(maxWidth: .infinity)
            }
            .onChange(of: segments.last?.id) { _, last in
                if let last { withAnimation { proxy.scrollTo(last, anchor: .bottom) } }
            }
        }
    }
}

private struct SegmentRow: View {
    let segment: TranscriptSegment

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.l) {
            Text(TranscriptMarkdown.timestamp(segment.start))
                .font(Typography.captionMono).foregroundStyle(Theme.faintInk)
                .frame(width: 56, alignment: .leading)
            VStack(alignment: .leading, spacing: Space.xs) {
                Eyebrow(text: SpeakerStyle.name(segment.speaker), color: SpeakerStyle.color(segment.speaker))
                Text(segment.text)
                    .font(Typography.reading).lineSpacing(Space.xs + 2).foregroundStyle(Theme.ink)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct Placeholder: View {
    let text: String

    var body: some View {
        Text(text).font(Typography.body).foregroundStyle(Theme.faintInk).multilineTextAlignment(.center)
            .padding(Space.xxl).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct SettingsView: View {
    @State private var key = ""
    @State private var hasKey: Bool
    @AppStorage(TranscriptionSettings.modelKey) private var model = TranscriptionSettings.models[0]

    init(hasKey: Bool = APIKeyStore.load() != nil) {
        _hasKey = State(initialValue: hasKey)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xl) {
            section("Groq API キー") {
                SecureField("gsk_…", text: $key)
                    .textFieldStyle(.plain).font(Typography.body)
                    .padding(.horizontal, Space.s).frame(height: Size.control)
                    .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(Theme.control))
                    .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).strokeBorder(Theme.hairline))
                HStack(spacing: Space.s) {
                    Button("保存") {
                        hasKey = APIKeyStore.save(key.trimmingCharacters(in: .whitespacesAndNewlines))
                        key = ""
                    }
                    .buttonStyle(SurfaceButtonStyle(kind: .strong))
                    .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("削除") { APIKeyStore.delete(); hasKey = false }
                        .buttonStyle(SurfaceButtonStyle(kind: .outline))
                        .disabled(!hasKey)
                    Spacer()
                    Text(hasKey ? "キーチェーンに保存済み" : "未設定")
                        .font(Typography.caption)
                        .foregroundStyle(hasKey ? Theme.faintInk : Theme.record)
                }
            }
            section("文字起こしのモデル") {
                Menu {
                    ForEach(TranscriptionSettings.models, id: \.self) { name in
                        Button(name) { model = name }
                    }
                } label: {
                    HStack {
                        Text(model).font(Typography.body).foregroundStyle(Theme.ink)
                        Spacer()
                        Image(systemName: "chevron.up.chevron.down").font(Typography.icon).foregroundStyle(Theme.faintInk)
                    }
                    .padding(.horizontal, Space.s).frame(height: Size.control)
                    .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(Theme.control))
                    .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).strokeBorder(Theme.hairline))
                    .contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
            }
        }
        .padding(Space.xl)
        .frame(width: 420, alignment: .topLeading)
        .background(Theme.canvas)
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Eyebrow(text: title)
            VStack(alignment: .leading, spacing: Space.m) { content() }
                .padding(Space.m)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(Theme.surface))
                .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).strokeBorder(Theme.hairline))
        }
    }
}
