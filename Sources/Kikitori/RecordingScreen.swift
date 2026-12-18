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
    let stop: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            bar
            if case .finishing(let done, let total) = stage {
                Rectangle().fill(Theme.hairline).frame(height: 2).overlay(alignment: .leading) {
                    GeometryReader { geometry in
                        Rectangle().fill(Theme.accent)
                            .frame(width: geometry.size.width * Double(done) / Double(max(total, 1)))
                    }
                }
            } else {
                Rectangle().fill(Theme.hairline).frame(height: 1)
            }
            ForEach(notices) { NoticeBanner(notice: $0) }
            if segments.isEmpty {
                Text(emptyText).font(.callout).foregroundStyle(Theme.secondaryInk)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                TranscriptList(segments: segments)
            }
        }
        .card()
    }

    private var bar: some View {
        HStack(spacing: 14) {
            Circle().fill(isFinishing ? Theme.faintInk : Theme.record).frame(width: 9, height: 9)
                .shadow(color: isFinishing ? .clear : Theme.record.opacity(0.5), radius: 4)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.ink).lineLimit(1)
                Text(status).font(.system(size: 11)).foregroundStyle(Theme.secondaryInk).lineLimit(1)
            }
            Spacer(minLength: 12)
            if !isFinishing {
                LevelChip(speaker: .me, level: meLevel)
                LevelChip(speaker: .other, level: otherLevel)
            }
            stopButton
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
    }

    private var stopButton: some View {
        Button(action: stop) {
            HStack(spacing: 8) {
                if case .finishing(let done, let total) = stage {
                    Text("清書中 \(done)/\(total)")
                } else {
                    RoundedRectangle(cornerRadius: 2).fill(Theme.record).frame(width: 9, height: 9)
                    Text("停止")
                    elapsedText.foregroundStyle(Theme.pillInk.opacity(0.6))
                }
            }
        }
        .buttonStyle(PillButtonStyle())
        .keyboardShortcut(.space, modifiers: [])
        .disabled(!isListening)
        .help("録音を止める（スペースキー）")
    }

    @ViewBuilder
    private var elapsedText: some View {
        if case .listening(let since) = stage {
            TimelineView(.periodic(from: since, by: 1)) { context in
                Text(elapsed(from: since, to: context.date)).monospacedDigit()
            }
        } else {
            Text(elapsed(from: .now, to: .now)).monospacedDigit()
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

/// A speaker's colored name and a small live waveform.
private struct LevelChip: View {
    let speaker: Speaker
    let level: () -> Double

    var body: some View {
        HStack(spacing: 6) {
            Eyebrow(text: SpeakerStyle.name(speaker), color: SpeakerStyle.color(speaker))
            Waveform(level: level, color: SpeakerStyle.color(speaker)).frame(width: 52, height: 20)
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(Capsule().fill(Theme.canvas))
    }
}

/// Elapsed time as `12:36`, or `1:02:03` past an hour.
func elapsed(from start: Date, to now: Date) -> String {
    let seconds = max(Int(now.timeIntervalSince(start)), 0)
    return seconds >= 3600
        ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
        : String(format: "%02d:%02d", seconds / 60, seconds % 60)
}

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
                    stop: toggle)
            }
            if let live = session.live {
                LiveSegments(live: live) { screen($0, "聞き取り中… 話し始めると、ここに文字が流れます", $1) }
            } else {
                screen([], "文字起こしはオフです", nil)
            }
        case .finishing(let done, let total):
            RecordingScreen(title: title, stage: .finishing(done: done, total: total),
                            segments: recorder.result?.transcript?.visibleSegments ?? [],
                            emptyText: "清書しています…", notices: notices(liveError: nil), stop: toggle)
        default:
            RecordingScreen(title: title, stage: .starting, segments: [], emptyText: "準備しています…", stop: toggle)
        }
    }

    private var recordingStart: Date? {
        if case .recording(let session) = recorder.phase { session.record.startedAt } else { nil }
    }

    private var title: String { startedAt.map(meetingTitle) ?? "新しい会議" }

    private func notices(liveError: String?) -> [Notice] {
        [recorder.notice.map { Notice(text: $0, tone: .warning, opensSettings: true) },
         liveError.map { Notice(text: $0, tone: .warning) }].compactMap { $0 }
    }

    private func toggle() { Task { await recorder.toggle() } }
}

private struct LiveSegments<Content: View>: View {
    @ObservedObject var live: LiveTranscription
    let content: ([TranscriptSegment], String?) -> Content

    var body: some View {
        content(live.segments.filter { $0.dropped == nil }.sorted { $0.start < $1.start }, live.error)
    }
}
