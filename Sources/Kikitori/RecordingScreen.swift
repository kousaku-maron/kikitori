import SwiftUI

/// The screen shown from 録音 until the final pass ends: the live transcript, under a thin bar.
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
    var emptyText = "聞き取り中…"
    var notices: [Notice] = []
    var meLevel: () -> Double = { 0 }
    var otherLevel: () -> Double = { 0 }
    /// Saves a new title; nil while there is no meeting folder yet.
    var rename: ((String?) -> Void)?
    /// Starts in the title field, for rendering previews.
    var editingTitle = false
    let stop: () -> Void
    @State private var spaceClaimed = false

    var body: some View {
        VStack(spacing: 0) {
            bar
            if case .finishing(let done, let total) = stage {
                ProgressLine(done: done, total: total)
            } else {
                Rectangle().fill(Theme.hairline).frame(height: 1)
            }
            ForEach(notices) { NoticeBanner(notice: $0) }
            if segments.isEmpty {
                Text(emptyText).type(.body).foregroundStyle(Theme.faintInk)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                TranscriptList(segments: segments)
            }
        }
        .card()
        .onPreferenceChange(SpaceKeyClaim.self) { claimed in
            MainActor.assumeIsolated { spaceClaimed = claimed }
        }
    }

    private var bar: some View {
        HStack(spacing: Space.m) {
            if isFinishing {
                Circle().fill(Theme.faintInk).frame(width: Size.buttonMark, height: Size.buttonMark)
                    .accessibilityHidden(true)
            } else {
                RecordingDot(size: Size.buttonMark)
            }
            VStack(alignment: .leading, spacing: 2) {
                if let rename {
                    InlineTitle(title, role: .body, editing: editingTitle, save: rename)
                } else {
                    Text(title).type(.body, strong: true).foregroundStyle(Theme.ink).lineLimit(1)
                }
                Text(status).type(.caption, digits: true).foregroundStyle(Theme.faintInk).lineLimit(1)
            }
            Spacer(minLength: Space.m)
            if !isFinishing {
                LevelChip(speaker: .me, level: meLevel)
                LevelChip(speaker: .other, level: otherLevel)
            }
            stopButton
        }
        .padding(.horizontal, Space.l).padding(.vertical, Space.m)
        .frame(minHeight: 56)
    }

    private var stopButton: some View {
        Button(action: stop) {
            HStack(spacing: Space.s) {
                if case .finishing(let done, let total) = stage {
                    Text("清書中")
                    Text("\(done)/\(total)").type(.button, strong: true, digits: true).opacity(0.6)
                } else {
                    RoundedRectangle(cornerRadius: 2.5).fill(Theme.record).frame(width: Size.buttonMark, height: Size.buttonMark)
                        .shadow(color: Theme.record.opacity(0.8), radius: 5)
                    Text("停止")
                    elapsedText.opacity(0.6)
                }
            }
        }
        .buttonStyle(SurfaceButtonStyle(kind: .primary, scale: .bar))
        .keyboardShortcut(spaceClaimed ? nil : KeyboardShortcut(.space, modifiers: []))
        .disabled(!isListening)
        .help("録音を止める（スペースキー）")
    }

    @ViewBuilder
    private var elapsedText: some View {
        if case .listening(let since) = stage {
            TimelineView(.periodic(from: since, by: 1)) { context in
                Text(elapsed(from: since, to: context.date)).type(.button, strong: true, digits: true)
            }
        } else {
            Text(elapsed(from: .now, to: .now)).type(.button, strong: true, digits: true)
        }
    }

    private var status: String {
        switch stage {
        case .starting: "準備しています…"
        case .listening: "聞き取り中…"
        case .finishing(let done, let total): total == 0 ? "清書を始めています…" : "清書しています… \(done)/\(total)"
        }
    }

    private var isListening: Bool { if case .listening = stage { true } else { false } }
    private var isFinishing: Bool { if case .finishing = stage { true } else { false } }
}

/// A speaker's name and a small live waveform.
private struct LevelChip: View {
    let speaker: Speaker
    let level: () -> Double

    var body: some View {
        HStack(spacing: Space.s) {
            Text(SpeakerStyle.name(speaker)).type(.body, strong: true).foregroundStyle(Theme.secondaryInk)
            Waveform(level: level, color: Theme.secondaryInk).frame(width: 64, height: 22)
        }
        .padding(.horizontal, Space.barButton).frame(height: Size.barButton)
        .background(RoundedRectangle(cornerRadius: Radius.pill, style: .continuous).fill(Theme.control))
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
            let screen = { (segments: [TranscriptSegment], emptyText: String, liveError: String?) in
                RecordingScreen(
                    title: title, stage: .listening(since: session.record.startedAt), segments: segments,
                    emptyText: emptyText, notices: notices(liveError: liveError),
                    meLevel: { meterLevel(source.micMeter.peak) }, otherLevel: { meterLevel(source.systemMeter.peak) },
                    rename: recorder.rename, stop: toggle)
            }
            if let live = session.live {
                LiveSegments(live: live) { segments, error, isReady in
                    screen(segments, isReady ? "聞き取り中… 話し始めると、ここに文字が流れます"
                        : "この Mac で文字にする準備をしています… 録音はもう始まっています", error)
                }
            } else {
                screen([], "文字起こしはオフです", nil)
            }
        case .finishing(let done, let total):
            RecordingScreen(title: title, stage: .finishing(done: done, total: total),
                            segments: recorder.result?.transcript?.visibleSegments ?? [],
                            emptyText: "清書しています…", notices: notices(liveError: nil), rename: recorder.rename, stop: toggle)
        default:
            RecordingScreen(title: title, stage: .starting, segments: [], emptyText: "準備しています…", stop: toggle)
        }
    }

    private var recordingStart: Date? {
        if case .recording(let session) = recorder.phase { session.record.startedAt } else { nil }
    }

    private var title: String { recorder.title ?? startedAt.map(meetingTitle) ?? "新しい会議" }

    private func notices(liveError: String?) -> [Notice] {
        [recorder.notice.map { Notice(text: $0, tone: .warning, opensSettings: true) },
         liveError.map { Notice(text: $0, tone: .warning) }].compactMap { $0 }
    }

    private func toggle() { Task { await recorder.toggle() } }
}

private struct LiveSegments<Content: View>: View {
    @ObservedObject var live: LiveTranscription
    let content: ([TranscriptSegment], String?, Bool) -> Content

    var body: some View {
        content(live.segments.filter { $0.dropped == nil }.sorted { $0.start < $1.start }, live.error, live.isReady)
    }
}
