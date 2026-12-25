import MeetingCore
import SpeakerCues
import SwiftUI

/// One bubble: the lines of one person that follow each other. Where a person starts, or goes on
/// after a pause, it shows the time, and the name when it is known or when others have names. A
/// short reply of somebody else that fell into it stands below it, in small letters.
struct ChatLine: Identifiable, Equatable {
    let joined: JoinedSegments
    let showsName: Bool
    /// Stays the same while the bubble grows.
    let id: String
    var text: String { joined.text }
    var start: Double { joined.first.start }
    var speaker: String { SpeakerStyle.name(joined.first) }
    var startsRun: Bool { joined.startsRun }
    var isMine: Bool { joined.first.speaker == .me }

    /// The replies below the bubble: 「青木　うん。」.
    var replies: [String] { joined.replies.map { "\(SpeakerStyle.name($0.first))　\($0.text)" } }

    /// What VoiceOver reads: 「自分、00:19、本文」, and after it 「相づち、青木、うん。」. Every bubble
    /// says who and when, since the side and the run it belongs to are only visible.
    var spokenLabel: String {
        (["\(speaker)、\(clock(start))、\(text)"] + joined.replies.map { "相づち、\(SpeakerStyle.name($0.first))、\($0.text)" })
            .joined(separator: "\n")
    }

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

    static func lines(_ segments: [TranscriptSegment], cues: [SpeakerCue] = []) -> [ChatLine] {
        let hasNames = segments.contains { $0.name != nil }
        var used: [String: Int] = [:]
        return JoinedSegments.join(segments, cues: cues, overReplies: true).map { joined in
            let start = joined.first.lineStart
            let repeats = used[start, default: 0]
            used[start] = repeats + 1
            return ChatLine(joined: joined, showsName: joined.startsRun && joined.first.speaker != .me && hasNames,
                            id: repeats == 0 ? start : "\(start)-\(repeats)")
        }
    }
}

/// The transcript as a chat: 自分 on the right in the accent, others on the left in gray.
/// Bubbles are at most 75% of the column, and never wider than 36 characters. `header` scrolls away
/// with the lines. Follows the newest line as it grows and lines are added, until
/// the user scrolls up to read; scrolling back down to the end follows again.
/// Focused, ↑↓ move bubble by bubble, Page Up and Down by ten, Home and End to the ends, and ⌘C
/// copies the bubble. With `sound`, Return plays it or stops it.
struct TranscriptList<Header: View>: View {
    let segments: [TranscriptSegment]
    var cues: [SpeakerCue] = []
    var sound: MeetingSound?
    /// Starts with the keyboard here, so the arrow keys work as soon as the page opens.
    var takesFocus = false
    /// Each new value brings the keyboard back here.
    var focusRequest = 0
    /// Opens at the line with this segment (`lineStart`), and puts the keyboard's mark on it.
    var place: String?
    /// The meeting goes on: opens at the newest line, and leaves the wrapping of the bubbles alone,
    /// or a growing one would change its width with every word.
    var isLive = false
    /// What floats over the end of the list.
    var bottomInset = Space.xxl
    /// Without it, no word can be added to the dictionary from here.
    var adding: TermAdding?
    @ViewBuilder let header: Header
    /// The line the keyboard is on.
    @State private var cursor: String?
    @State private var follow = FollowsEnd()
    @FocusState private var focused: Bool
    @Environment(\.textSize) private var textSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static var end: String { "end" }

    var body: some View {
        let lines = ChatLine.lines(segments, cues: cues)
        let measure = 36 * TextRole.reading.size(textSize) + 2 * Space.l
        GeometryReader { geometry in
            let bubbleWidth = min(min(geometry.size.width - 2 * Space.xxl, Size.column * TextRole.reading.size(textSize) / 15) * 0.75, measure)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        header
                        LazyVStack(spacing: 0) {
                            ForEach(lines) { line in
                                ChatBubble(line: line, maxWidth: bubbleWidth, isBalanced: !isLive, isFocused: focused && cursor == line.id, sound: sound)
                                    .padding(.top, line.startsRun ? Space.l : Space.xs)
                                    .id(line.id)
                            }
                        }
                        Color.clear.frame(height: bottomInset).id(Self.end)
                    }
                    .column()
                    .background(GeometryReader { content in
                        let frame = content.frame(in: .named("transcript"))
                        Color.clear.onChange(of: frame, initial: true) { _, frame in
                            follow.moved(top: frame.minY, bottom: frame.maxY, height: geometry.size.height)
                        }
                    })
                }
                .coordinateSpace(name: "transcript")
                .onChange(of: lines.last) { old, last in
                    guard let last, old == nil || follow.isOn else { return }
                    // A line that grows several times a second must not restart an animation each time.
                    withAnimation(reduceMotion || old?.id == last.id ? nil : .default) { proxy.scrollTo(Self.end, anchor: .bottom) }
                }
                .focusable()
                .focused($focused)
                .focusEffectDisabled()
                .takesKeyboard(if: takesFocus) { focused = true }
                .onChange(of: focusRequest) { focused = true }
                .onAppear { if isLive { proxy.scrollTo(Self.end, anchor: .bottom) } }
                .task {
                    guard let place, let line = lines.first(where: { $0.joined.holds(place) }) else { return }
                    cursor = line.id
                    AccessibilityNotification.Announcement(line.spokenLabel).post()
                    // The first time only guesses how high the lines above are, which are not laid out yet.
                    for _ in 0..<3 {
                        proxy.scrollTo(line.id, anchor: .center)
                        try? await Task.sleep(for: .milliseconds(50))
                    }
                }
                .onKeyPress(keys: [.upArrow, .downArrow, .pageUp, .pageDown, .home, .end]) { press in
                    guard let next = ChatLine.move(press.key, from: cursor, in: lines) else { return .ignored }
                    cursor = next
                    proxy.scrollTo(next)
                    return .handled
                }
                .onKeyPress(.return) {
                    guard let sound, let line = lines.first(where: { $0.id == cursor }) else { return .ignored }
                    sound.toggle(line)
                    return .handled
                }
                .onChange(of: segments) { sound?.keep(lines) }
                .onCopyCommand {
                    lines.first { $0.id == cursor }.map { [NSItemProvider(object: $0.text as NSString)] } ?? []
                }
                .accessibilityLabel("文字起こし")
                .addsTerms(adding, from: lines.first { focused && $0.id == cursor })
            }
        }
    }
}

/// Whether the list keeps to its end. Only the user moves the content down, so that stops it;
/// reaching the end starts it again. New lines and scrolling to them only move the content up.
struct FollowsEnd: Equatable {
    private(set) var isOn = true
    private var top: CGFloat = 0

    mutating func moved(top: CGFloat, bottom: CGFloat, height: CGFloat) {
        if bottom <= height + 24 {
            isOn = true
        } else if top > self.top + 1 {
            isOn = false
        }
        self.top = top
    }
}

private struct ChatBubble: View {
    let line: ChatLine
    let maxWidth: CGFloat
    let isBalanced: Bool
    let isFocused: Bool
    let sound: MeetingSound?

    var body: some View {
        let alignment: HorizontalAlignment = line.isMine ? .trailing : .leading
        VStack(alignment: alignment, spacing: Space.xs) {
            if line.startsRun {
                Text(header).type(.caption, digits: true).foregroundStyle(Theme.faintInk)
                    .lineLimit(1).truncationMode(.middle)
                    .padding(.horizontal, Space.xs).padding(.bottom, 2)
            }
            BalancedLines(maxWidth: maxWidth - 2 * Space.l, isOn: isBalanced) {
                Text(line.text)
                    .type(.reading)
                    .foregroundStyle(line.isMine ? Theme.onAccent : Theme.ink)
                    .textSelection(.enabled)
            }
            .padding(.horizontal, Space.l).padding(.vertical, Space.m)
            .background(RoundedRectangle(cornerRadius: Radius.bubble, style: .continuous)
                .fill(line.isMine ? Theme.accent : Theme.fill))
            .focusRing(isFocused, radius: Radius.bubble)
            .playButton(sound, for: line, isChosen: isFocused)
            .frame(maxWidth: maxWidth, alignment: line.isMine ? .trailing : .leading)
            if !line.replies.isEmpty {
                VStack(alignment: alignment, spacing: 2) {
                    ForEach(Array(line.replies.enumerated()), id: \.offset) { Text($0.element).type(.caption) }
                }
                .foregroundStyle(Theme.secondaryInk)
                .textSelection(.enabled)
                .padding(.horizontal, Space.xs)
                .frame(maxWidth: maxWidth, alignment: line.isMine ? .trailing : .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: line.isMine ? .trailing : .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(line.spokenLabel)
        .playAction(sound, for: line)
        .offersTerm(from: line)
    }

    private var header: String {
        let time = clock(line.start)
        return line.showsName ? "\(line.speaker)　\(time)" : time
    }
}

/// A time as `12:36`, or `1:02:03` past an hour.
func clock(_ seconds: TimeInterval) -> String {
    let s = max(Int(seconds), 0)
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
        : String(format: "%02d:%02d", s / 60, s % 60)
}
