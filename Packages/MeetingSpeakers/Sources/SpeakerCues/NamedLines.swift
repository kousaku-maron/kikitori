/// A piece of transcribed text with its time: a word or a whole segment.
public struct TimedText: Equatable, Sendable {
    public var text: String
    public var start: Double
    public var end: Double

    public init(text: String, start: Double, end: Double) {
        self.text = text
        self.start = start
        self.end = end
    }
}

public struct NamedLine: Equatable, Sendable {
    /// Nil when nothing says who it was.
    public var name: String?
    public var line: TimedText

    public init(name: String?, line: TimedText) {
        self.name = name
        self.line = line
    }
}

extension SpeakerNamer {
    /// Names each segment, splitting it where the speaker changes between words. Returns the lines
    /// of each segment, in order.
    ///
    /// The segment's own text is cut, since the word list may lack punctuation: each word is found
    /// in it, and what lies between words stays with the word before. A segment whose words cannot
    /// be found is named as a whole, so no text is ever lost.
    ///
    /// `stillGrows` says that more words will follow the last one, as in a line that is being spoken.
    /// `voices` checks the names against the sound, when there is a whole recording to learn it from.
    public func lines(segments: [TimedText], words: [TimedText], stillGrows: Bool = false, voices: KnownVoices? = nil) -> [[NamedLine]] {
        var remaining = words[...]
        var before: NamedLine?
        return segments.map { segment in
            var placed: [(offset: Int, word: TimedText)] = []
            let text = Array(segment.text)
            var cursor = 0
            while let word = remaining.first {
                let letters = Array(word.text.filter { !$0.isWhitespace })
                guard !letters.isEmpty else { remaining.removeFirst(); continue }
                if let found = Self.find(letters, in: text, from: cursor) {
                    placed.append((found.lowerBound, word))
                    cursor = found.upperBound
                    remaining.removeFirst()
                } else if word.start < segment.end, cursor < text.count {
                    remaining.removeFirst()  // written differently in the segment
                } else {
                    break  // belongs to the next segment
                }
            }
            let lines = split(segment, text: text, at: placed, after: before, stillGrows: stillGrows, voices: voices)
            before = lines.last
            return lines
        }
    }

    private func split(_ segment: TimedText, text: [Character], at words: [(offset: Int, word: TimedText)], after before: NamedLine?,
                       stillGrows: Bool, voices: KnownVoices?) -> [NamedLine] {
        var runs: [Run] = []
        for (offset, word) in words {
            let name = name(from: word.start, to: word.end)
            runs.add(Run(name: name, likely: name ?? likelyName(from: word.start, to: word.end), offset: offset,
                         start: max(word.start, runs.last?.end ?? segment.start), end: word.end))
        }
        // Someone else's short "yes" is seldom in the middle of a sentence, so there the voice is enough.
        runs = runs.indices.reduce(into: []) { result, i in
            var run = runs[i]
            let beside = [i > 0 ? runs[i - 1].name : nil, i + 1 < runs.count ? runs[i + 1].name : nil]
            if run.name == nil, beside.contains(where: { $0 != nil && $0 == run.likely }) { run.name = run.likely }
            result.add(run)
        }
        if runs.isEmpty { runs = [Run(name: name(from: segment.start, to: segment.end), offset: 0, start: segment.start, end: segment.end)] }
        if let voices { runs = checked(runs, by: voices) }
        runs = mended(runs, of: words, in: text, stillGrows: stillGrows, voices: voices)
        if let divider, runs.count > 1 {
            let phrases = phrases(of: words, in: text, divider: divider)
            runs = whole(phrases, namedBy: runs, in: text, after: before)
            runs = mended(runs, of: phrases.map { ($0.offset, $0.word) }, in: text, stillGrows: stillGrows, voices: voices)
        }
        guard runs.count > 1 else { return [NamedLine(name: runs[0].name, line: segment)] }
        runs[0].offset = 0
        runs[0].start = segment.start
        runs[runs.count - 1].end = max(segment.end, runs[runs.count - 1].start)
        return runs.indices.map { i in
            let upper = i + 1 < runs.count ? runs[i + 1].offset : text.count
            let piece = String(text[runs[i].offset..<upper])
            return NamedLine(name: runs[i].name,
                             line: TimedText(text: piece.trimmed, start: runs[i].start, end: max(runs[i].end, runs[i].start)))
        }
    }

    /// The words put together to phrases. Each phrase keeps the parts it is made of.
    private func phrases(of words: [(offset: Int, word: TimedText)], in text: [Character], divider: WordDivider) -> [Phrase] {
        let links = Phrases(text, words: divider(String(text)))
        return words.reduce(into: []) { result, next in
            let (offset, word) = next
            guard let last = result.last else { return result.append(Phrase(offset: offset, parts: [(offset, word)])) }
            let isOne = switch links.link(at: offset) {
            case .startsPhrase: false
            case .hangsOnWordBefore: word.start - last.word.end < Self.sentencePause
            case .insideWord: true
            }
            if isOne { result[result.count - 1].parts.append((offset, word)) } else { result.append(Phrase(offset: offset, parts: [(offset, word)])) }
        }
    }

    /// One name for each phrase. The marks are late, so the speaker often seems to change inside one.
    ///
    /// Inside a sentence the one who begins the phrase says all of it. At the start of a sentence the mark
    /// of the person before is often still going out, so there the rest of the phrase and the words after
    /// it count more than that name.
    private func whole(_ phrases: [Phrase], namedBy runs: [Run], in text: [Character], after line: NamedLine?) -> [Run] {
        func written(_ i: Int) -> String {
            String(text[phrases[i].offset..<(phrases.indices.contains(i + 1) ? phrases[i + 1].offset : text.count)])
        }
        let parts = phrases.map { phrase in
            phrase.parts.map { part in
                (name: runs.last { $0.offset <= part.offset }?.name, length: max(part.word.end - part.word.start, 0.01))
            }
        }
        /// Whoever says most of the phrase, of those it has a name for.
        func most(_ i: Int, but other: String? = nil) -> String? {
            var seconds: [String: Double] = [:]
            for part in parts[i] { if let name = part.name, name != other { seconds[name, default: 0] += part.length } }
            return seconds.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key
        }
        var names: [String?] = []
        for i in phrases.indices {
            let head = parts[i][0].name
            guard parts[i].contains(where: { $0.name != head }) else { names.append(head); continue }
            let previous: (name: String?, end: Double) = i > 0 ? (names[i - 1], phrases[i - 1].word.end) : (line?.name, line?.line.end ?? -.infinity)
            let pause = phrases[i].word.start - previous.end
            if i > 0, !Sentence.ends(written(i - 1)), pause < Self.sentencePause {
                // Whoever goes on, or else, without a name at its start, only the sentence can say (`mended`).
                let goesOn = previous.name != nil && !ShortReply.isReply(written(i - 1))
                names.append(goesOn && (head == nil || head == previous.name) ? head : most(i))
            } else if let head, head == previous.name, pause < Self.doubtfulPause {
                let goesOn = phrases.indices.contains(i + 1) && !Sentence.ends(written(i))
                    && phrases[i + 1].word.start - phrases[i].word.end < Self.sentencePause
                let next = goesOn ? most(i + 1) : nil
                let isReply = ShortReply.isReply(written(i))
                let isShort = parts[i].reduce(0) { $0 + ($1.name == head ? $1.length : -$1.length) } < 0
                names.append(most(i, but: head) ?? (isReply && next != nil ? next : isShort ? nil : head))
            } else {
                names.append(most(i))
            }
        }
        return phrases.indices.reduce(into: []) { result, i in
            let word = phrases[i].word
            result.add(Run(name: names[i], offset: phrases[i].offset, start: max(word.start, result.last?.end ?? word.start), end: word.end))
        }
    }

    /// Takes a name away where the voice is clearly not theirs, and names whoever is without one where
    /// the voice is clearly somebody's.
    private func checked(_ runs: [Run], by voices: KnownVoices) -> [Run] {
        runs.reduce(into: []) { result, run in
            var run = run
            let opinion = voices.opinion(from: run.start, to: run.end)
            let lit = lit(from: run.start, to: run.end)
            if let name = run.name, opinion.rulesOut(name, isLit: lit.contains(.person(name))) { run.name = nil }
            run.name = run.name ?? opinion.speaker(among: lit)
            result.add(run)
        }
    }

    /// Gives the pieces cut out of a sentence back to whoever says it. For a moment two marks are lit,
    /// or none, or the next speaker's comes early, and a few letters lose their name or get another.
    ///
    /// A piece without a name takes the one it hangs on, before it or after it. A reply is no sentence
    /// to go on from, but the last words of a line that still grows may become one. The piece keeps
    /// no name where the two sides are two people, where it is a reply itself, and where a mark or a
    /// voice says it was somebody else. A sliver with a name takes the name of the rest of its sentence.
    private func mended(_ runs: [Run], of words: [(offset: Int, word: TimedText)], in text: [Character], stillGrows: Bool,
                        voices: KnownVoices?) -> [Run] {
        guard runs.count > 1 else { return runs }
        var pieces: [Piece] = []
        var run = 0
        for i in words.indices {
            while run + 1 < runs.count, runs[run + 1].offset <= words[i].offset { run += 1 }
            let written = String(text[words[i].offset..<(i + 1 < words.count ? words[i + 1].offset : text.count)])
            let word = words[i].word
            if let last = pieces.last, last.name == runs[run].name, !Sentence.ends(last.text) {
                pieces[pieces.count - 1].text += written
                pieces[pieces.count - 1].end = max(last.end, word.end)
            } else {
                pieces.append(Piece(name: runs[run].name, text: written, offset: words[i].offset, start: word.start, end: word.end))
            }
        }
        /// Whether the piece after `i` goes on in its sentence.
        func goesOn(_ i: Int, within pause: Double = Self.sentencePause) -> Bool {
            pieces.indices.contains(i) && pieces.indices.contains(i + 1) && !Sentence.ends(pieces[i].text)
                && !Sentence.isWhole(pieces[i].text, before: pieces[i + 1].text)
                && pieces[i + 1].start - pieces[i].end < pause
        }
        let before = pieces
        let growing = stillGrows ? pieces.indices.last : nil
        func isSource(_ i: Int) -> Bool { i == growing || !ShortReply.isReply(pieces[i].text) }
        func beside(_ i: Int, within pause: Double = Self.sentencePause) -> [Int] {
            (goesOn(i - 1, within: pause) ? [i - 1] : []) + (goesOn(i, within: pause) ? [i + 1] : [])
        }
        func fits(_ name: String, _ i: Int, marks: Bool = true) -> Bool {
            let (start, end) = (pieces[i].start, pieces[i].end)
            return canBe(name, from: start, to: end, marks: marks)
                && voices?.opinion(from: start, to: end).rulesOut(name, isLit: lit(from: start, to: end).contains(.person(name))) != true
        }
        for i in pieces.indices where before[i].name == nil && !ShortReply.isReply(pieces[i].text) {
            guard let source = beside(i).first(where: isSource), let name = before[source].name,
                  beside(i, within: Self.doubtfulPause).allSatisfy({ before[$0].name == name }),
                  fits(name, i) else { continue }
            pieces[i].name = name
        }
        for i in pieces.indices.dropFirst() where goesOn(i - 1) {
            guard let first = pieces[i - 1].name, let second = pieces[i].name, first != second else { continue }
            let (short, name) = pieces[i].length <= pieces[i - 1].length ? (i, first) : (i - 1, second)
            guard pieces[short].length < Self.sliver, !ShortReply.isReply(pieces[short].text),
                  fits(name, short, marks: false) else { continue }
            pieces[short].name = name
        }
        var result: [Run] = []
        for piece in pieces {
            result.add(Run(name: piece.name, offset: piece.offset, start: max(piece.start, result.last?.end ?? piece.start), end: piece.end))
        }
        return result
    }

    /// People go on in a sentence after less than this.
    private static let sentencePause = 0.5
    /// After less than this it may still be the same sentence, so another name there leaves it open.
    private static let doubtfulPause = 1.0
    /// Less than this is too short for a mark to say that the speaker changed inside a sentence.
    private static let sliver = 0.5

    /// Where `word` next appears, ignoring spaces inside it, within a short reach of `start`.
    private static func find(_ word: [Character], in text: [Character], from start: Int) -> Range<Int>? {
        for first in start..<min(start + 12, text.count) where text[first] == word[0] {
            var (at, matched) = (first, 0)
            while at < text.count, matched < word.count {
                if text[at] == word[matched] { matched += 1 } else if !text[at].isWhitespace { break }
                at += 1
            }
            if matched == word.count { return first..<at }
        }
        return nil
    }
}

/// Words that one person says: a word, and those that hang on it.
private struct Phrase {
    /// Where it starts in the text of the segment.
    var offset: Int
    var parts: [(offset: Int, word: TimedText)]
    var word: TimedText {
        TimedText(text: parts.map(\.word.text).joined(), start: parts[0].word.start, end: parts.map(\.word.end).max()!)
    }
}

/// Words in a row with the same name, in one sentence.
private struct Piece {
    var name: String?
    var text: String
    /// Where it starts in the text of the segment.
    var offset: Int
    var start: Double
    var end: Double
    var length: Double { end - start }
}

/// Words in a row with the same name.
private struct Run {
    var name: String?
    /// Whose voice it was, when that is the same for every word.
    var likely: String?
    /// Where it starts in the text of the segment.
    var offset: Int
    var start: Double
    var end: Double
}

private extension [Run] {
    mutating func add(_ run: Run) {
        guard let last, last.name == run.name else { return append(run) }
        self[count - 1].end = Swift.max(last.end, run.end)
        if last.likely != run.likely { self[count - 1].likely = nil }
    }
}

private extension String {
    var trimmed: String {
        var slice = self[...]
        while slice.first?.isWhitespace == true { slice.removeFirst() }
        while slice.last?.isWhitespace == true { slice.removeLast() }
        return String(slice)
    }
}
