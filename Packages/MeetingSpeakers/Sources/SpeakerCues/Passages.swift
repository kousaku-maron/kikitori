/// One line of a transcript, as `Passage.join` sees it.
public struct SpokenLine: Equatable, Sendable {
    public var isMine: Bool
    /// Who it was among the others. Nil when nothing says who.
    public var name: String?
    /// Seconds from the start of the recording.
    public var start: Double
    public var end: Double
    public var text: String

    public init(isMine: Bool, name: String?, start: Double, end: Double, text: String) {
        self.isMine = isMine
        self.name = name
        self.start = start
        self.end = end
        self.text = text
    }
}

/// Lines that read as one: a bubble on the screen, a paragraph in the Markdown. Only for reading;
/// transcript.json keeps every line and its times.
public struct Passage: Equatable, Sendable {
    /// Where its lines are in what `join` got.
    public var lines: Range<Int>
    public var text: String
    /// The passage before is the same person without a pause, and ended only because it got long.
    public var continues: Bool
    /// What others said in between to show that they listen. Their lines are among `lines`, and
    /// their words are not in `text`.
    public var replies: [Passage] = []

    /// A pause this long starts a new passage, which shows its own time. People stop for a second or
    /// two to breathe and think, and the times of a line are off by about one, so a shorter limit
    /// would cut sentences. After five seconds something else has usually happened.
    static let longestPause = 5.0
    /// From this many letters on, the next passage starts at the end of a sentence. That is six
    /// lines in the widest bubble, about as long as a paragraph on a screen, or 40 s of talk.
    static let comfortable = 200
    /// From this many on, it starts at the next line, for text without 。 and the like.
    static let longest = 300
    /// A shorter gap between two lines is no pause: the text was cut while the person went on.
    static let shortestPause = 0.5

    /// Joins the lines of one person that follow each other. `lines` are the ones to show, in order
    /// of `start`.
    ///
    /// Whether a line starts a passage depends on its beginning and on the lines before it, not on
    /// how long it is. While recording, only the last line of a track grows, so no passage breaks up
    /// or moves as it does.
    ///
    /// With `overReplies`, a 「はい」 of somebody else does not end the passage it falls into. That is
    /// known when the person goes on, so the 「はい」 is a passage of its own until then.
    public static func join(_ lines: [SpokenLine], cues: [SpeakerCue] = [], overReplies: Bool = false) -> [Passage] {
        var evidence = Evidence(cues)
        var passages: [Passage] = []
        var seen = Evidence.Seen()
        /// The last line of the last passage.
        var end = 0
        for (index, line) in lines.enumerated() {
            if overReplies, let reply = reply(before: index, in: lines, to: passages) {
                passages.removeLast()
                passages[passages.count - 1].replies.append(reply)
                passages[passages.count - 1].lines = passages[passages.count - 1].lines.lowerBound..<index
                end = reply.lines.lowerBound - 1
                seen = .init()  // both sides have a name
            }
            let isUnknown = !line.isMine && line.name == nil
            let now = isUnknown ? evidence.seen(from: line.start, to: line.end) : .init()
            if let last = passages.last, case let before = lines[end],
               before.isMine == line.isMine, before.name == line.name, line.start - before.end < longestPause, !seen.contradicts(now) {
                seen = seen.narrowed(by: now)
                if last.text.count < longest, last.text.count < comfortable || !endsSentence(last.text) {
                    passages[passages.count - 1].text += joint(last.text, line.text, pause: line.start - before.end) + line.text
                    passages[passages.count - 1].lines = last.lines.lowerBound..<index + 1
                } else {
                    passages.append(Passage(lines: index..<index + 1, text: line.text, continues: true))
                }
            } else {
                seen = now
                passages.append(Passage(lines: index..<index + 1, text: line.text, continues: false))
            }
            end = index
        }
        return passages
    }

    /// The last passage, when it is one short reply and the person before it goes on at `index`. An
    /// answer to a question is no such reply. An unnamed person cannot be known to be the same one.
    private static func reply(before index: Int, in lines: [SpokenLine], to passages: [Passage]) -> Passage? {
        guard let reply = passages.last, passages.count > 1, case let talk = passages[passages.count - 2],
              case let before = lines[reply.lines.lowerBound - 1], case let next = lines[index],
              before.isMine == next.isMine, before.name == next.name, next.isMine || next.name != nil,
              case let other = lines[reply.lines.lowerBound], other.isMine != next.isMine || other.name != next.name,
              next.start - before.end < longestPause, reply.replies.isEmpty,
              // While it can still grow into more than a reply, it ends now.
              lines[reply.lines].allSatisfy({ $0.end < next.start + shortestPause }),
              ShortReply.isListening(reply.text), !Sentence.asks(talk.text) else { return nil }
        return reply
    }

    private static func endsSentence(_ text: String) -> Bool { text.last.map("。．.！!？?".contains) ?? false }

    /// What goes between two lines. No word or mark is added or taken away: where the first line
    /// ends without a mark and a pause follows, a wide space shows it, as in subtitles.
    static func joint(_ first: String, _ second: String, pause: Double) -> String {
        let opening = "「『（(【〈《“\"'"
        guard let end = first.last, let start = second.first, !opening.contains(end) else { return "" }
        if start.isPunctuation, !opening.contains(start) { return "" }
        if end.isWestern, start.isWestern || ".,!?;:".contains(end) { return " " }
        if end.isPunctuation { return "" }
        return pause >= shortestPause ? "\u{3000}" : ""
    }
}

private extension Character {
    /// Part of a script that puts spaces between words.
    var isWestern: Bool { unicodeScalars.first!.value < 0x250 && (isLetter || isNumber || isPunctuation) }
}

/// Who the cues say was speaking, to tell apart two others without names. It never names anybody:
/// that is `SpeakerNamer`'s work, and it already found these lines too unsure.
private struct Evidence {
    /// The people on the page and the separated voices, which cannot be compared with each other.
    struct Seen {
        var people: Set<SpeakerCue.Who> = []
        var voices: Set<SpeakerCue.Who> = []

        /// Both say who it was, and they have nobody in common.
        func contradicts(_ other: Seen) -> Bool {
            Self.differ(people, other.people) || Self.differ(voices, other.voices)
        }

        /// Who can have said both.
        func narrowed(by other: Seen) -> Seen {
            Seen(people: Self.common(people, other.people), voices: Self.common(voices, other.voices))
        }

        private static func differ(_ a: Set<SpeakerCue.Who>, _ b: Set<SpeakerCue.Who>) -> Bool {
            !a.isEmpty && !b.isEmpty && a.isDisjoint(with: b)
        }

        private static func common(_ a: Set<SpeakerCue.Who>, _ b: Set<SpeakerCue.Who>) -> Set<SpeakerCue.Who> {
            a.isEmpty ? b : b.isEmpty ? a : a.intersection(b)
        }
    }

    /// Less than this is the edge of somebody else's cue.
    private static let shortest = 0.3

    private var stretches: ArraySlice<Stretch>

    init(_ cues: [SpeakerCue]) {
        stretches = cues.filter { $0.source != .oneOnOne }.flatMap { $0.voice == nil ? Stretch.lit($0) : [Stretch.heard($0)] }
            .sorted { $0.start < $1.start }[...]
    }

    /// Whoever was there for at least half as long as the one there longest. The mark that the last
    /// speaker leaves on counts only while it is all there is. Ask in order of `start`.
    mutating func seen(from start: Double, to end: Double) -> Seen {
        stretches = stretches.drop { $0.end <= start }
        var sure: [SpeakerCue.Who: Double] = [:], fading = sure, voices = sure
        for stretch in stretches {
            if stretch.start >= end { break }
            let overlap = min(stretch.end, end) - max(stretch.start, start)
            guard overlap > 0 else { continue }
            if case .voice = stretch.who {
                voices[stretch.who, default: 0] += overlap
            } else if stretch.isFading {
                fading[stretch.who, default: 0] += overlap
            } else {
                sure[stretch.who, default: 0] += overlap
            }
        }
        let people = Self.most(sure)
        return Seen(people: people.isEmpty ? Self.most(fading) : people, voices: Self.most(voices))
    }

    private static func most(_ times: [SpeakerCue.Who: Double]) -> Set<SpeakerCue.Who> {
        let longest = times.values.max() ?? 0
        return Set(times.filter { $0.value >= max(longest / 2, shortest) }.keys)
    }
}
