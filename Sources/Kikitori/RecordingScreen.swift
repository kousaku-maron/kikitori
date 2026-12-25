import MeetingCore
import SpeakerCues
import SwiftUI

/// The page of the meeting being recorded: the title, the live transcript, and the dock with the
/// time, the two levels, and 停止. The recording does not need it: any other page can take its place.
struct RecordingScreen: View {
    enum Stage {
        /// Waiting for permissions and the devices.
        case starting
        case listening(since: Date)
    }

    let title: String
    let stage: Stage
    let segments: [TranscriptSegment]
    var cues: [SpeakerCue] = []
    /// Shown when there are no segments yet.
    var waiting = Waiting.listening
    var notices: [Notice] = []
    var meLevel: () -> Double = { 0 }
    var otherLevel: () -> Double = { 0 }
    /// Saves a new title; nil while there is no meeting folder yet.
    var rename: ((String?) -> Void)?
    /// Starts in the title field, for rendering previews.
    var editingTitle = false
    /// Each new value starts editing the title.
    var titleEdits = 0
    /// Goes back to the list; nil until the recording has started.
    var close: (() -> Void)?
    let stop: () -> Void
    @State private var spaceClaimed = false

    /// Why there are no lines yet.
    enum Waiting {
        case starting, loadingModel, listening, off

        var words: (title: String, text: String) {
            switch self {
            case .starting: ("準備しています…", "マイクと、この Mac の音につないでいます。")
            case .loadingModel: ("録音はもう始まっています", "この Mac で文字にする準備をしています…")
            case .listening: ("聞き取っています", "話し始めると、ここに会話が流れます。")
            case .off: ("録音だけしています", "いまは文字になりません。音声は、この Mac に残ります。")
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: Space.m) {
                if let rename {
                    InlineTitle(title, role: .title, editing: editingTitle, editRequest: titleEdits, save: rename)
                } else {
                    Text(title).type(.title).foregroundStyle(Theme.ink).lineLimit(1)
                }
                ForEach(notices) { NoticeBanner(notice: $0) }
            }
            .padding(.top, Space.l).padding(.bottom, Space.m).column()
            if segments.isEmpty {
                EmptyPage(title: waiting.words.title, text: waiting.words.text).padding(.bottom, Space.dock)
            } else {
                TranscriptList(segments: segments, cues: cues, isLive: true, bottomInset: Space.dock) { EmptyView() }
            }
        }
        .dock { Dock { controls } }
        .onPreferenceChange(SpaceKeyClaim.self) { claimed in
            MainActor.assumeIsolated { spaceClaimed = claimed }
        }
        .modifier(BackToList(hasEscapeKey: !spaceClaimed, close: close))
    }

    private var controls: some View {
        HStack(spacing: Space.l) {
            HStack(spacing: Space.s) {
                RecordingDot().opacity(isListening ? 1 : 0.4)
                elapsedText.type(.dock, strong: true, digits: true).foregroundStyle(Theme.onDock)
            }
            .accessibilityElement(children: .combine).accessibilityLabel("録音中")
            Level(speaker: .me, level: meLevel)
            Level(speaker: .other, level: otherLevel)
            StopButton(keyHint: "space", stop: stop)
                .keyboardShortcut(spaceClaimed ? nil : KeyboardShortcut(.space, modifiers: []))
                .disabled(!isListening)
                .help("録音を止める（スペースキー）")
        }
        .padding(.leading, Space.xl - 4).padding(.trailing, (Size.dock - Size.dockButton) / 2)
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

/// A capsule set into the dock.
private struct DockButtonStyle: PrimitiveButtonStyle {
    enum Kind {
        /// 停止.
        case light
        /// Shows its shape only under the pointer.
        case plain
    }

    let kind: Kind

    func makeBody(configuration: Configuration) -> some View {
        KeyboardButton(configuration: configuration, face: Face(kind: kind), radius: Radius.pill)
    }

    private struct Face: ButtonStyle {
        let kind: Kind
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .foregroundStyle(Theme.onDockButton)
                .padding(.horizontal, Space.l).frame(minHeight: Size.dockButton)
                .background(Capsule().fill(kind == .light ? Theme.dockButton : Theme.onDock.opacity(hovering ? 0.1 : 0)))
                .opacity(isEnabled ? configuration.isPressed ? 0.8 : 1 : 0.5)
                .contentShape(Capsule())
                .onHover { hovering = $0 }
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

/// The dock on every other page while a recording runs. Its left side leads back to the recording.
/// The space bar does nothing here, so that reading an old meeting cannot end the new one.
struct RecordingDock: View {
    let since: Date
    let open: () -> Void
    let stop: () -> Void

    var body: some View {
        Dock {
            HStack(spacing: Space.s) {
                Button(action: open) {
                    HStack(spacing: Space.s) {
                        RecordingDot()
                        TimelineView(.periodic(from: since, by: 1)) { context in
                            Text(elapsed(from: since, to: context.date)).type(.dock, strong: true, digits: true)
                        }
                        .foregroundStyle(Theme.onDock)
                        Text("録音に戻る").type(.dock).foregroundStyle(Theme.onDockFaint)
                    }
                }
                .buttonStyle(DockButtonStyle(kind: .plain))
                .help("録音中の会議に戻る")
                .accessibilityLabel("録音中。録音中の会議に戻る")
                StopButton(keyHint: "⌘R", stop: stop).help("録音を止める（⌘R）")
            }
            .padding(.leading, Space.s).padding(.trailing, (Size.dock - Size.dockButton) / 2)
        }
    }
}

private struct StopButton: View {
    let keyHint: String
    let stop: () -> Void

    var body: some View {
        Button(action: stop) {
            HStack(spacing: Space.s) {
                RoundedRectangle(cornerRadius: 2.5).fill(Theme.record).frame(width: Size.mark, height: Size.mark)
                Text("停止").type(.dock, strong: true)
                KeyHint(key: keyHint, color: Theme.onDockButton.opacity(0.7))
            }
        }
        .buttonStyle(DockButtonStyle(kind: .light))
        .accessibilityLabel("停止")
    }
}

/// Feeds `RecordingScreen` from the recorder.
struct RecorderScreen: View {
    @ObservedObject var recorder: Recorder
    @ObservedObject var library: MeetingLibrary
    /// Taken once, or the page of the finished meeting would start typing again.
    @Binding var request: DetailRequest?
    let close: () -> Void
    @State private var titleEdits = 0

    var body: some View {
        content.onChange(of: request, initial: true) {
            if request?.field == .title { titleEdits += 1 }
            request = nil
        }
    }

    @ViewBuilder
    private var content: some View {
        if case .recording(let session) = recorder.phase {
            let source = session.source
            let item = library.items.first { $0.id == session.record.id }
            let screen = { (segments: [TranscriptSegment], waiting: RecordingScreen.Waiting, liveError: Notice?) in
                RecordingScreen(
                    title: (item?.record ?? session.record).displayTitle, stage: .listening(since: session.record.startedAt), segments: segments, cues: session.meet?.speakersSoFar ?? [],
                    waiting: waiting, notices: recorder.problems + [recorder.notice, liveError].compactMap { $0 },
                    meLevel: { meterLevel(source.micMeter.peak) }, otherLevel: { meterLevel(source.systemMeter.peak) },
                    rename: item.map { item in { library.rename(item, to: $0) } }, titleEdits: titleEdits, close: close, stop: recorder.stop)
            }
            if let live = session.live {
                LiveSegments(live: live) { segments, error, isReady in
                    screen(segments, isReady ? .listening : .loadingModel, error)
                }
            } else {
                screen([], .off, nil)
            }
        } else {
            RecordingScreen(title: "新しい会議", stage: .starting, segments: [], waiting: .starting, stop: {})
        }
    }
}

private struct LiveSegments<Content: View>: View {
    @ObservedObject var live: LiveTranscription
    let content: ([TranscriptSegment], Notice?, Bool) -> Content

    var body: some View {
        content(live.segments.filter { $0.dropped == nil }.sorted { $0.start < $1.start }, live.error, live.isReady)
    }
}
