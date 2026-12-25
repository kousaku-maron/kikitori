import MeetingCore
import SwiftUI

/// The audio of the meeting on the page. A transcript without one shows no way to play.
struct MeetingSound {
    let player: VoicePlayer
    let meeting: String
    let folder: URL

    init?(of item: MeetingLibrary.Item, player: VoicePlayer?) {
        guard let player, item.audioSize != nil else { return nil }
        (self.player, meeting, folder) = (player, item.id, item.folder)
    }

    @MainActor
    func toggle(_ line: ChatLine, from index: Int = 0) { player.toggle(line, from: index, of: meeting, in: folder) }

    /// After the text changed: what plays may be in no bubble any more.
    @MainActor
    func keep(_ lines: [ChatLine]) {
        if let playing = player.playing, !lines.contains(where: { $0.id == playing.bubble.line }) { player.stop() }
    }
}

extension EnvironmentValues {
    /// How far down the pointer is on every bubble, for tests: SwiftUI follows the real pointer.
    @Entry var previewsPointer: CGFloat?
}

extension View {
    /// A play button beside the bubble while the pointer or the keyboard is on it, and while it plays.
    @ViewBuilder
    func playButton(_ sound: MeetingSound?, for line: ChatLine, isChosen: Bool) -> some View {
        if let sound { modifier(PlayButton(player: sound.player, sound: sound, line: line, isChosen: isChosen)) } else { self }
    }

    /// The same for VoiceOver, which reads the bubble as one element.
    @ViewBuilder
    func playAction(_ sound: MeetingSound?, for line: ChatLine) -> some View {
        if let sound { modifier(PlayAction(player: sound.player, sound: sound, line: line)) } else { self }
    }
}

private struct PlayButton: ViewModifier {
    @ObservedObject var player: VoicePlayer
    let sound: MeetingSound
    let line: ChatLine
    let isChosen: Bool
    /// How far down the pointer is, on the bubble and on the strip beside it. Leaving one may be told
    /// after entering the other.
    @State private var onBubble: CGFloat?
    @State private var onStrip: CGFloat?
    @Environment(\.textSize) private var textSize
    @Environment(\.previewsPointer) private var previewsPointer

    private static let size: CGFloat = 24, gap = Space.s

    func body(content: Content) -> some View {
        let bubble = VoicePlayer.Bubble(meeting: sound.meeting, line: line.id)
        VStack(alignment: line.isMine ? .trailing : .leading, spacing: Space.xs) {
            content
                .onContinuousHover { onBubble = $0.height }
                .overlay(alignment: line.isMine ? .leading : .trailing) {
                    GeometryReader { geometry in
                        strip(height: geometry.size.height, playing: player.playing?.bubble == bubble ? player.playing : nil)
                    }
                    .frame(width: Self.size + Self.gap)
                    .offset(x: (Self.size + Self.gap) * (line.isMine ? -1 : 1))
                }
            if player.failed == bubble {
                Text("この部分の音声を再生できませんでした").type(.caption).foregroundStyle(Theme.secondaryInk).padding(.horizontal, Space.xs)
            }
        }
    }

    /// The button stands at the row where the sound starts: the one of the line under the pointer.
    private func strip(height: CGFloat, playing: VoicePlayer.Playing?) -> some View {
        let text = max(height - 2 * Space.m, 1)
        // The line height that `TextRole.lineSpacing` aims at.
        let count = max(Int((text / (TextRole.reading.size(textSize) * 1.62)).rounded()), 1)
        let rowHeight = text / CGFloat(count)
        let rows = BubbleRows(line.joined, rows: count)
        let pointer = previewsPointer ?? onStrip ?? onBubble
        let index = playing?.from ?? pointer.map { rows.line(atRow: min(max(Int(($0 - Space.m) / rowHeight), 0), count - 1)) } ?? 0
        return Color.clear
            .contentShape(Rectangle())
            .overlay(alignment: line.isMine ? .topLeading : .topTrailing) {
                if playing != nil || pointer != nil || isChosen {
                    Button { sound.toggle(line, from: index) } label: {
                        Image(systemName: playing == nil ? "play.fill" : "stop.fill")
                    }
                    .buttonStyle(Face(isPlaying: playing != nil, size: Self.size))
                    .focusable(false)
                    .disabled(player.isRecording)
                    .help(player.isRecording ? "録音中は再生できません" : (playing == nil ? "この発言を聞く" : "止める") + (isChosen ? "（return）" : ""))
                    .offset(y: Space.m + rowHeight * (CGFloat(rows.row(ofLine: index)) + 0.5) - Self.size / 2)
                }
            }
            .onContinuousHover { onStrip = $0.height }
    }

    private struct Face: ButtonStyle {
        let isPlaying: Bool
        let size: CGFloat
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .font(.system(size: 10))
                .foregroundStyle(isPlaying ? Theme.onAccent : Theme.secondaryInk)
                .frame(width: size, height: size)
                .background(Circle().fill(isPlaying ? Theme.accent : hovering && isEnabled ? Theme.fill : .clear))
                .opacity(isEnabled ? configuration.isPressed ? 0.75 : 1 : 0.45)
                .contentShape(Circle())
                .onHover { hovering = $0 }
        }
    }
}

private struct PlayAction: ViewModifier {
    @ObservedObject var player: VoicePlayer
    let sound: MeetingSound
    let line: ChatLine

    func body(content: Content) -> some View {
        let bubble = VoicePlayer.Bubble(meeting: sound.meeting, line: line.id)
        let isPlaying = player.playing?.bubble == bubble
        content
            .accessibilityValue(isPlaying ? "再生中" : player.failed == bubble ? "音声を再生できませんでした" : "")
            .accessibilityActions {
                if !player.isRecording { Button(isPlaying ? "止める" : "この発言を聞く") { sound.toggle(line) } }
            }
    }
}

private extension HoverPhase {
    /// nil when the pointer has left.
    var height: CGFloat? { if case .active(let point) = self { point.y } else { nil } }
}
