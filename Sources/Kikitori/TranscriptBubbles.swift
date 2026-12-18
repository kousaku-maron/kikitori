import SwiftUI

/// One transcript segment as a chat line. A run is a stretch of segments by one speaker;
/// only its first line shows the time, and the name when it is known or when others have names.
struct ChatLine: Identifiable, Equatable {
    let segment: TranscriptSegment
    let startsRun: Bool
    let showsName: Bool
    var id: String { segment.id }
    var isMine: Bool { segment.speaker == .me }

    /// What VoiceOver reads: 「自分、00:19、本文」. Every line says who and when, since the side
    /// and the run it belongs to are only visible.
    var spokenLabel: String { "\(SpeakerStyle.name(segment))、\(clock(segment.start))、\(segment.text)" }

    /// The line a key moves to from `current`, or from just before the first line.
    static func move(_ key: KeyEquivalent, from current: String?, in lines: [ChatLine]) -> String? {
        guard !lines.isEmpty else { return nil }
        let index = lines.firstIndex { $0.id == current } ?? -1
        let target: Int? = switch key {
        case .upArrow: index - 1
        case .downArrow: index + 1
        case .pageUp: index - 10
        case .pageDown: index + 10
        case .home: 0
        case .end: lines.count - 1
        default: nil
        }
        return target.map { lines[min(max($0, 0), lines.count - 1)].id }
    }

    static func lines(_ segments: [TranscriptSegment]) -> [ChatLine] {
        let sorted = segments.sorted { $0.start < $1.start }
        let hasNames = sorted.contains { $0.name != nil }
        var previous: TranscriptSegment?
        return sorted.map { segment in
            defer { previous = segment }
            let startsRun = segment.speaker != previous?.speaker || segment.name != previous?.name
            return ChatLine(segment: segment, startsRun: startsRun,
                            showsName: startsRun && segment.speaker != .me && hasNames)
        }
    }
}

/// The transcript as a chat: 自分 on the right in the accent, others on the left in gray.
/// Bubbles are at most 70% of the width, and never wider than 36 characters, which keeps long
/// lines readable in a wide window. Follows the newest line as lines are added.
/// Focused, ↑↓ move line by line, Page Up and Down by ten, Home and End to the ends, and ⌘C
/// copies the line.
struct TranscriptList: View {
    let segments: [TranscriptSegment]
    /// The line the keyboard is on.
    @State private var cursor: String?
    @FocusState private var focused: Bool
    @Environment(\.textSize) private var textSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let lines = ChatLine.lines(segments)
        let measure = 36 * TextRole.reading.size(textSize) + 2 * Space.l
        GeometryReader { geometry in
            let bubbleWidth = min((geometry.size.width - 2 * Space.xxl) * 0.7, measure)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(lines) { line in
                            ChatBubble(line: line, maxWidth: bubbleWidth, isFocused: focused && cursor == line.id)
                                .padding(.top, line.startsRun ? Space.l : Space.xs)
                                .id(line.id)
                        }
                    }
                    .padding(.horizontal, Space.xxl).padding(.top, Space.s).padding(.bottom, Space.xl)
                }
                .onChange(of: lines.last?.id) { _, last in
                    if let last { withAnimation(reduceMotion ? nil : .default) { proxy.scrollTo(last, anchor: .bottom) } }
                }
                .focusable()
                .focused($focused)
                .focusEffectDisabled()
                .onKeyPress(keys: [.upArrow, .downArrow, .pageUp, .pageDown, .home, .end]) { press in
                    guard let next = ChatLine.move(press.key, from: cursor, in: lines) else { return .ignored }
                    cursor = next
                    proxy.scrollTo(next)
                    return .handled
                }
                .onCopyCommand {
                    lines.first { $0.id == cursor }.map { [NSItemProvider(object: $0.segment.text as NSString)] } ?? []
                }
                .accessibilityLabel("文字起こし")
            }
        }
    }
}

private struct ChatBubble: View {
    let line: ChatLine
    let maxWidth: CGFloat
    let isFocused: Bool

    var body: some View {
        let alignment: HorizontalAlignment = line.isMine ? .trailing : .leading
        VStack(alignment: alignment, spacing: Space.xs) {
            if line.startsRun {
                Text(header).type(.caption, digits: true).foregroundStyle(Theme.faintInk)
                    .lineLimit(1).truncationMode(.middle)
                    .padding(.horizontal, Space.xs)
            }
            BalancedLines(maxWidth: maxWidth - 2 * Space.l) {
                Text(line.segment.text)
                    .type(.reading)
                    .foregroundStyle(line.isMine ? Theme.onAccent : Theme.ink)
                    .textSelection(.enabled)
            }
            .padding(.horizontal, Space.l).padding(.vertical, Space.m)
            .background(RoundedRectangle(cornerRadius: Radius.bubble, style: .continuous)
                .fill(line.isMine ? Theme.accent : Theme.bubble))
            .focusRing(isFocused, radius: Radius.bubble)
            .frame(maxWidth: maxWidth, alignment: line.isMine ? .trailing : .leading)
        }
        .frame(maxWidth: .infinity, alignment: line.isMine ? .trailing : .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(line.spokenLabel)
    }

    private var header: String {
        let time = clock(line.segment.start)
        return line.showsName ? "\(SpeakerStyle.name(line.segment)) · \(time)" : time
    }
}

/// A time as `12:36`, or `1:02:03` past an hour.
func clock(_ seconds: TimeInterval) -> String {
    let s = max(Int(seconds), 0)
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
        : String(format: "%02d:%02d", s / 60, s % 60)
}
