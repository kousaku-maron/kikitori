import SwiftUI

/// The page shown from 録音開始 until the final pass ends: the title, the live transcript, and the
/// dock with the time, the two levels, and 停止.
struct RecordingScreen: View {
    enum Stage {
        /// Waiting for permissions and the devices.
        case starting
        case listening(since: Date)
        case finishing(done: Int, total: Int)
    }

    let title: String
    let stage: Stage
    let segments: [TranscriptSegment]
    /// Shown when there are no segments yet.
    var waiting = Waiting.listening
    var notices: [Notice] = []
    var meLevel: () -> Double = { 0 }
    var otherLevel: () -> Double = { 0 }
    /// Saves a new title; nil while there is no meeting folder yet.
    var rename: ((String?) -> Void)?
    /// Starts in the title field, for rendering previews.
    var editingTitle = false
    let stop: () -> Void
    @State private var spaceClaimed = false

    /// Why there are no lines yet.
    enum Waiting {
        case starting, loadingModel, listening, off, finishing

        var words: (title: String, text: String) {
            switch self {
            case .starting: ("準備しています…", "マイクと、この Mac の音につないでいます。")
            case .loadingModel: ("録音はもう始まっています", "この Mac で文字にする準備をしています…")
            case .listening: ("聞き取っています", "話し始めると、ここに会話が流れます。")
            case .off: ("録音だけしています", "いまは文字になりません。音声は、この Mac に残ります。")
            case .finishing: ("清書しています…", "録音を、はじめから文字にしています。")
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: Space.m) {
                if let rename {
                    InlineTitle(title, role: .title, editing: editingTitle, save: rename)
                } else {
                    Text(title).type(.title).foregroundStyle(Theme.ink).lineLimit(1)
                }
                ForEach(notices) { NoticeBanner(notice: $0) }
            }
            .padding(.top, Space.l).padding(.bottom, Space.m).column()
            if segments.isEmpty {
                EmptyPage(title: waiting.words.title, text: waiting.words.text).padding(.bottom, Space.dock)
            } else {
                TranscriptList(segments: segments, bottomInset: Space.dock) { EmptyView() }
            }
        }
        .dock { Dock { controls } }
        .onPreferenceChange(SpaceKeyClaim.self) { claimed in
            MainActor.assumeIsolated { spaceClaimed = claimed }
        }
    }

    @ViewBuilder
    private var controls: some View {
        switch stage {
        case .finishing(let done, let total):
            HStack(spacing: Space.m) {
                Text("清書中").type(.dock, strong: true).foregroundStyle(Theme.onDock)
                ProgressLine(done: done, total: total, track: Theme.onDock.opacity(0.2), color: Theme.onDock).frame(width: 140)
                Text(total == 0 ? "…" : "\(done)/\(total)").type(.body, digits: true).foregroundStyle(Theme.onDockFaint)
            }
            .padding(.horizontal, Space.xl)
        case .starting, .listening:
            HStack(spacing: Space.l) {
                HStack(spacing: Space.s) {
                    RecordingDot().opacity(isListening ? 1 : 0.4)
                    elapsedText.type(.dock, strong: true, digits: true).foregroundStyle(Theme.onDock)
                }
                .accessibilityElement(children: .combine).accessibilityLabel("録音中")
                Level(speaker: .me, level: meLevel)
                Level(speaker: .other, level: otherLevel)
                Button(action: stop) {
                    HStack(spacing: Space.s) {
                        RoundedRectangle(cornerRadius: 2.5).fill(Theme.record).frame(width: Size.mark, height: Size.mark)
                        Text("停止").type(.dock, strong: true)
                        KeyHint(key: "space", color: Theme.onDockButton.opacity(0.7))
                    }
                }
                .buttonStyle(StopButtonStyle())
                .keyboardShortcut(spaceClaimed ? nil : KeyboardShortcut(.space, modifiers: []))
                .disabled(!isListening)
                .help("録音を止める（スペースキー）")
                .accessibilityLabel("停止")
            }
            .padding(.leading, Space.xl - 4).padding(.trailing, (Size.dock - Size.dockButton) / 2)
        }
    }

    @ViewBuilder
    private var elapsedText: some View {
        if case .listening(let since) = stage {
            TimelineView(.periodic(from: since, by: 1)) { context in Text(elapsed(from: since, to: context.date)) }
        } else {
            Text(elapsed(from: .now, to: .now))
        }
    }

    private var isListening: Bool { if case .listening = stage { true } else { false } }
}

/// A light capsule set into the dock.
private struct StopButtonStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        KeyboardButton(configuration: configuration, face: Face(), radius: Radius.pill)
    }

    private struct Face: ButtonStyle {
        @Environment(\.isEnabled) private var isEnabled

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .foregroundStyle(Theme.onDockButton)
                .padding(.horizontal, Space.l).frame(minHeight: Size.dockButton)
                .background(Capsule().fill(Theme.dockButton))
                .opacity(isEnabled ? configuration.isPressed ? 0.8 : 1 : 0.5)
                .contentShape(Capsule())
        }
    }
}

/// A speaker's name and a small live waveform.
private struct Level: View {
    let speaker: Speaker
    let level: () -> Double

    var body: some View {
        HStack(spacing: Space.s) {
            Text(SpeakerStyle.name(speaker)).type(.caption).foregroundStyle(Theme.onDockFaint)
            Waveform(level: level, color: Theme.onDock).frame(width: 48, height: 18)
        }
        .accessibilityElement()
        .accessibilityLabel("\(SpeakerStyle.name(speaker))の音")
        .accessibilityValue(level() > 0.1 ? "入っています" : "静かです")
    }
}

func elapsed(from start: Date, to now: Date) -> String { clock(now.timeIntervalSince(start)) }

/// Feeds `RecordingScreen` from the recorder.
struct RecorderScreen: View {
    @ObservedObject var recorder: Recorder
    /// Kept after recording stops, so the title stays during the final pass.
    @State private var startedAt: Date?

    var body: some View {
        content
            .onChange(of: recordingStart, initial: true) { _, start in
                if let start { startedAt = start }
            }
    }

    @ViewBuilder
    private var content: some View {
        switch recorder.phase {
        case .recording(let session):
            let source = session.source
            let screen = { (segments: [TranscriptSegment], waiting: RecordingScreen.Waiting, liveError: Notice?) in
                RecordingScreen(
                    title: title, stage: .listening(since: session.record.startedAt), segments: segments,
                    waiting: waiting, notices: notices(liveError: liveError),
                    meLevel: { meterLevel(source.micMeter.peak) }, otherLevel: { meterLevel(source.systemMeter.peak) },
                    rename: recorder.rename, stop: toggle)
            }
            if let live = session.live {
                LiveSegments(live: live) { segments, error, isReady in
                    screen(segments, isReady ? .listening : .loadingModel, error)
                }
            } else {
                screen([], .off, nil)
            }
        case .finishing(let done, let total):
            RecordingScreen(title: title, stage: .finishing(done: done, total: total),
                            segments: recorder.result?.transcript?.visibleSegments ?? [],
                            waiting: .finishing, notices: notices(liveError: nil), rename: recorder.rename, stop: toggle)
        default:
            RecordingScreen(title: title, stage: .starting, segments: [], waiting: .starting, stop: toggle)
        }
    }

    private var recordingStart: Date? {
        if case .recording(let session) = recorder.phase { session.record.startedAt } else { nil }
    }

    private var title: String { recorder.title ?? startedAt.map(meetingTitle) ?? "新しい会議" }

    private func notices(liveError: Notice?) -> [Notice] { [recorder.notice, liveError].compactMap { $0 } }

    private func toggle() { Task { await recorder.toggle() } }
}

private struct LiveSegments<Content: View>: View {
    @ObservedObject var live: LiveTranscription
    let content: ([TranscriptSegment], Notice?, Bool) -> Content

    var body: some View {
        content(live.segments.filter { $0.dropped == nil }.sorted { $0.start < $1.start }, live.error, live.isReady)
    }
}
