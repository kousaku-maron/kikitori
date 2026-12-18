import SwiftUI

/// One transcript segment as a chat line. A run is a stretch of segments by one speaker;
/// only its first line shows the time (and the name, when several people other than 自分 talk).
struct ChatLine: Identifiable, Equatable {
    let segment: TranscriptSegment
    let startsRun: Bool
    let showsName: Bool
    var id: String { segment.id }
    var isMine: Bool { segment.speaker == .me }

    static func lines(_ segments: [TranscriptSegment]) -> [ChatLine] {
        let sorted = segments.sorted { $0.start < $1.start }
        let others = Set(sorted.map(\.speaker).filter { $0 != .me })
        var previous: Speaker?
        return sorted.map { segment in
            defer { previous = segment.speaker }
            let startsRun = segment.speaker != previous
            return ChatLine(segment: segment, startsRun: startsRun,
                            showsName: startsRun && segment.speaker != .me && others.count > 1)
        }
    }
}

/// The transcript as a chat: 自分 on the right in the accent, others on the left in gray.
/// Bubbles are at most 70% of the width. Follows the newest line as lines are added.
struct TranscriptList: View {
    let segments: [TranscriptSegment]

    var body: some View {
        let lines = ChatLine.lines(segments)
        GeometryReader { geometry in
            let bubbleWidth = (geometry.size.width - 2 * Space.xxl) * 0.7
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(lines) { line in
                            ChatBubble(line: line, maxWidth: bubbleWidth)
                                .padding(.top, line.startsRun ? Space.l : Space.xs)
                                .id(line.id)
                        }
                    }
                    .padding(.horizontal, Space.xxl).padding(.top, Space.s).padding(.bottom, Space.xl)
                }
                .onChange(of: lines.last?.id) { _, last in
                    if let last { withAnimation { proxy.scrollTo(last, anchor: .bottom) } }
                }
            }
        }
    }
}

private struct ChatBubble: View {
    let line: ChatLine
    let maxWidth: CGFloat

    var body: some View {
        let alignment: HorizontalAlignment = line.isMine ? .trailing : .leading
        VStack(alignment: alignment, spacing: Space.xs) {
            if line.startsRun {
                Text(header).font(Typography.captionMono).foregroundStyle(Theme.faintInk)
                    .padding(.horizontal, Space.xs)
            }
            Text(line.segment.text)
                .font(Typography.reading).lineSpacing(Space.xs)
                .foregroundStyle(line.isMine ? Theme.onAccent : Theme.ink)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, Space.m).padding(.vertical, Space.s)
                .background(RoundedRectangle(cornerRadius: Radius.bubble, style: .continuous)
                    .fill(line.isMine ? Theme.accent : Theme.bubble))
                .frame(maxWidth: maxWidth, alignment: line.isMine ? .trailing : .leading)
        }
        .frame(maxWidth: .infinity, alignment: line.isMine ? .trailing : .leading)
    }

    private var header: String {
        let time = clock(line.segment.start)
        return line.showsName ? "\(SpeakerStyle.name(line.segment.speaker)) · \(time)" : time
    }
}

/// A time as `12:36`, or `1:02:03` past an hour.
func clock(_ seconds: TimeInterval) -> String {
    let s = max(Int(seconds), 0)
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
        : String(format: "%02d:%02d", s / 60, s % 60)
}
