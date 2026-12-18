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

struct MainView: View {
    @ObservedObject var recorder: Recorder
    @ObservedObject var library: MeetingLibrary
    @State private var selection: String?

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Label("録音", systemImage: "record.circle").tag(Optional<String>.none)
                Section("過去の会議") {
                    ForEach(library.items) { item in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.record.startedAt.formatted(date: .abbreviated, time: .shortened))
                            Text(stateLabel(item.record.state)).font(.caption).foregroundStyle(.secondary)
                        }
                        .tag(Optional(item.id))
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200)
        } detail: {
            if let id = selection, let item = library.items.first(where: { $0.id == id }) {
                MeetingDetailView(item: item, library: library).id(item.id)
            } else {
                ContentView(recorder: recorder)
            }
        }
        .onAppear { library.refresh() }
        .onChange(of: recorder.isIdle) { _, _ in library.refresh() }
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

struct MeetingDetailView: View {
    let item: MeetingLibrary.Item
    @ObservedObject var library: MeetingLibrary
    @State private var transcript: Transcript?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading) {
                    Text(item.record.startedAt.formatted(date: .long, time: .shortened)).font(.headline)
                    if let ended = item.record.endedAt {
                        Text("長さ \(TranscriptMarkdown.timestamp(ended.timeIntervalSince(item.record.startedAt)))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                switch library.activity[item.id] {
                case .transcribing(let done, let total):
                    ProgressView(value: Double(done), total: Double(max(total, 1))).frame(width: 120)
                    Text("清書中 \(done)/\(total)").font(.caption)
                case .exporting:
                    ProgressView().controlSize(.small)
                    Text("書き出し中").font(.caption)
                case nil where item.record.state == .recording || item.record.state == .transcribing:
                    Text("録音中または清書中").font(.caption).foregroundStyle(.secondary)
                case nil:
                    Button("清書し直す") { Task { await library.retranscribe(item); transcript = library.transcript(of: item) } }
                    Button("生データを書き出す") { Task { await library.export(item) } }
                        .buttonStyle(.borderedProminent)
                }
                Button { NSWorkspace.shared.open(item.folder) } label: { Image(systemName: "folder") }
                    .help("会議フォルダを開く")
            }
            .padding(16)
            if let message = library.messages[item.id] {
                Text(message).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 16).padding(.bottom, 8)
            }
            Divider()
            if let transcript, !transcript.visibleSegments.isEmpty {
                TranscriptList(segments: transcript.visibleSegments)
            } else {
                Placeholder(text: "文字起こしがありません。「清書し直す」で作れます。")
            }
        }
        .onAppear { transcript = library.transcript(of: item) }
    }
}

struct ContentView: View {
    @ObservedObject var recorder: Recorder

    var body: some View {
        VStack(spacing: 0) {
            RecordingControls(recorder: recorder)
                .padding(16)
            Divider()
            transcript
        }
    }

    @ViewBuilder
    private var transcript: some View {
        switch recorder.phase {
        case .recording(let session):
            if let live = session.live {
                LiveTranscriptView(live: live)
            } else {
                Placeholder(text: "文字起こしはオフです")
            }
        case .finishing(let done, let total):
            VStack(spacing: 0) {
                ProgressView(value: Double(done), total: Double(max(total, 1))) {
                    Text("清書しています… \(done)/\(total)").font(.caption)
                }
                .padding(.horizontal, 16).padding(.vertical, 8)
                TranscriptList(segments: recorder.result?.transcript?.visibleSegments ?? [])
            }
        default:
            if let transcript = recorder.result?.transcript {
                TranscriptList(segments: transcript.visibleSegments)
            } else {
                Placeholder(text: "「録音」を押すと、ここに自分と相手の発言が流れます")
            }
        }
    }
}

private struct RecordingControls: View {
    @ObservedObject var recorder: Recorder

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 16) {
                Button(action: { Task { await recorder.toggle() } }) {
                    Text(buttonTitle).frame(width: 80)
                }
                .controlSize(.large)
                .keyboardShortcut(.space, modifiers: [])
                .disabled(isBusy)

                VStack(spacing: 6) {
                    if case .recording(let session) = recorder.phase {
                        TimelineView(.periodic(from: .now, by: 1 / 20)) { context in
                            HStack {
                                Text(elapsed(from: session.record.startedAt, to: context.date))
                                    .font(.system(size: 22, weight: .medium, design: .monospaced))
                                VStack(spacing: 4) {
                                    MeterRow(label: "自分", peak: session.source.micMeter.peak)
                                    MeterRow(label: "相手", peak: session.source.systemMeter.peak)
                                }
                            }
                        }
                    } else {
                        HStack {
                            Text("00:00:00")
                                .font(.system(size: 22, weight: .medium, design: .monospaced))
                                .foregroundStyle(.secondary)
                            VStack(spacing: 4) {
                                MeterRow(label: "自分", peak: 0)
                                MeterRow(label: "相手", peak: 0)
                            }
                        }
                    }
                }
            }
            if case .failed(let message) = recorder.phase {
                Text(message).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            if let notice = recorder.notice {
                HStack {
                    Text(notice).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    SettingsLink { Text("設定を開く") }.font(.caption)
                }
            }
            if case .recording(let session) = recorder.phase, let live = session.live {
                LiveErrorView(live: live)
            }
        }
    }

    private var isBusy: Bool {
        switch recorder.phase {
        case .starting, .finishing: true
        default: false
        }
    }

    private var buttonTitle: String {
        switch recorder.phase {
        case .recording: "停止"
        case .finishing: "清書中"
        default: "録音"
        }
    }
}

private struct LiveErrorView: View {
    @ObservedObject var live: LiveTranscription

    var body: some View {
        if let error = live.error {
            Text(error).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct LiveTranscriptView: View {
    @ObservedObject var live: LiveTranscription

    var body: some View {
        TranscriptList(segments: live.segments.filter { $0.dropped == nil }.sorted { $0.start < $1.start })
    }
}

struct TranscriptList: View {
    let segments: [TranscriptSegment]

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(segments) { segment in
                        SegmentRow(segment: segment).id(segment.id)
                    }
                }
                .padding(16)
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
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(TranscriptMarkdown.timestamp(segment.start))
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            Text(segment.speaker == .me ? "自分" : "相手")
                .font(.caption.bold())
                .foregroundStyle(segment.speaker == .me ? Color.blue : Color.green)
                .frame(width: 28, alignment: .leading)
            Text(segment.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct Placeholder: View {
    let text: String

    var body: some View {
        Text(text).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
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

private struct MeterRow: View {
    let label: String
    let peak: Float

    var body: some View {
        HStack {
            Text(label).font(.caption).frame(width: 28, alignment: .leading)
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule().fill(.green).frame(width: geometry.size.width * CGFloat(level))
                }
            }
            .frame(height: 6)
        }
    }

    /// Maps peak amplitude to 0...1 on a -60...0 dBFS scale.
    private var level: Float {
        guard peak > 0 else { return 0 }
        return min(max((20 * log10(peak) + 60) / 60, 0), 1)
    }
}

private func elapsed(from start: Date, to now: Date) -> String {
    let seconds = max(Int(now.timeIntervalSince(start)), 0)
    return String(format: "%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
}
