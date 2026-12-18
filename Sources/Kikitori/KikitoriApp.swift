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
        }
        Settings {
            SettingsView()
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
    @State private var selection: SidebarItem?
    @State private var scope: MeetingScope = .all
    @State private var dismissedNotice: String?

    init(recorder: Recorder, library: MeetingLibrary, selection: SidebarItem? = .scope(.all)) {
        self.recorder = recorder
        self.library = library
        _selection = State(initialValue: selection)
    }

    var body: some View {
        Group {
            if recorder.isIdle {
                NavigationSplitView {
                    MeetingSidebar(library: library, selection: $selection, scope: $scope, record: record)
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
            if !library.folders.contains(id, in: scope) { scope = .all }
            selection = .meeting(id)
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch selection {
        case .meeting(let id):
            if let item = library.items.first(where: { $0.id == id }) {
                MeetingDetailView(item: item, library: library).id(item.id)
            } else {
                Placeholder(text: "会議が見つかりません")
            }
        case .scope, nil:
            VStack(spacing: 16) {
                Image(systemName: "waveform").font(.system(size: 30, weight: .light)).foregroundStyle(Theme.faintInk)
                Text("左の一覧から会議を選ぶか、「録音を始める」を押してください").foregroundStyle(Theme.secondaryInk)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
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

/// The big black 録音 button. The space bar presses it too.
struct RecordButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Circle().fill(Theme.record).frame(width: 9, height: 9)
                Text("録音を始める")
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 3)
        }
        .buttonStyle(PillButtonStyle())
        .keyboardShortcut(.space, modifiers: [])
        .help("録音を始める（スペースキー）")
    }
}

struct MeetingDetailView: View {
    let item: MeetingLibrary.Item
    @ObservedObject var library: MeetingLibrary
    @State private var transcript: Transcript?

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(meetingTitle(item.record.startedAt))
                        .font(.system(size: 20, weight: .bold)).foregroundStyle(Theme.ink)
                    Text(meta).font(.system(size: 12)).foregroundStyle(Theme.secondaryInk)
                }
                Spacer(minLength: 12)
                switch library.activity[item.id] {
                case .transcribing(let done, let total):
                    ProgressView(value: Double(done), total: Double(max(total, 1))).frame(width: 120)
                    Text("清書中 \(done)/\(total)").font(.caption).foregroundStyle(Theme.secondaryInk)
                case .exporting:
                    ProgressView().controlSize(.small)
                    Text("書き出し中").font(.caption).foregroundStyle(Theme.secondaryInk)
                case nil where item.record.state == .recording || item.record.state == .transcribing:
                    Text("録音中または清書中").font(.caption).foregroundStyle(Theme.secondaryInk)
                case nil:
                    Button("清書し直す") { Task { await library.retranscribe(item); transcript = library.transcript(of: item) } }
                        .buttonStyle(PillButtonStyle(prominent: false))
                    Button("生データを書き出す") { Task { await library.export(item) } }
                        .buttonStyle(PillButtonStyle())
                }
                Button { NSWorkspace.shared.open(item.folder) } label: { Image(systemName: "folder") }
                    .buttonStyle(PillButtonStyle(prominent: false))
                    .help("会議フォルダを開く")
            }
            .padding(.horizontal, 22).padding(.top, 20).padding(.bottom, 14)
            if let message = library.messages[item.id] {
                Text(message).font(.caption).foregroundStyle(Theme.secondaryInk)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 22).padding(.bottom, 10)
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
            parts.append("長さ \(durationLabel(ended.timeIntervalSince(item.record.startedAt)))")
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
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: notice.tone == .error ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill")
            Text(notice.text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if notice.opensSettings { SettingsLink { Text("設定を開く") } }
            if notice.dismissible {
                Button(action: dismiss) { Image(systemName: "xmark") }.buttonStyle(.borderless).help("閉じる")
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(notice.tone == .error ? Theme.error : Theme.warning)
        .padding(.horizontal, 18).padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background((notice.tone == .error ? Theme.error : Theme.warning).opacity(0.08))
    }
}

/// Transcript lines: a small time, the speaker's colored name, then the words. Follows the
/// newest line as lines are added.
struct TranscriptList: View {
    let segments: [TranscriptSegment]

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    ForEach(segments) { segment in
                        SegmentRow(segment: segment).id(segment.id)
                    }
                }
                .frame(maxWidth: 760)
                .padding(.horizontal, 28).padding(.vertical, 24)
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
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(TranscriptMarkdown.timestamp(segment.start))
                .font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.faintInk)
                .frame(width: 58, alignment: .leading)
            VStack(alignment: .leading, spacing: 5) {
                Eyebrow(text: SpeakerStyle.name(segment.speaker), color: SpeakerStyle.color(segment.speaker))
                Text(segment.text)
                    .font(.system(size: 14.5)).lineSpacing(5).foregroundStyle(Theme.ink)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct Placeholder: View {
    let text: String

    var body: some View {
        Text(text).foregroundStyle(Theme.secondaryInk).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct SettingsView: View {
    @State private var key = ""
    @State private var hasKey = APIKeyStore.load() != nil
    @AppStorage(TranscriptionSettings.modelKey) private var model = TranscriptionSettings.models[0]

    var body: some View {
        Form {
            Section("Groq API キー") {
                SecureField("gsk_…", text: $key)
                HStack {
                    Button("保存") {
                        hasKey = APIKeyStore.save(key.trimmingCharacters(in: .whitespacesAndNewlines))
                        key = ""
                    }
                    .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("削除") { APIKeyStore.delete(); hasKey = false }.disabled(!hasKey)
                    Spacer()
                    Text(hasKey ? "キーチェーンに保存済み" : "未設定").foregroundStyle(hasKey ? .green : .orange)
                }
            }
            Section("文字起こしのモデル") {
                Picker("モデル", selection: $model) {
                    ForEach(TranscriptionSettings.models, id: \.self) { Text($0) }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 420)
    }
}
