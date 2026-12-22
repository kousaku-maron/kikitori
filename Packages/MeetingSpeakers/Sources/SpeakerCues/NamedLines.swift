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
    public func lines(segments: [TimedText], words: [TimedText]) -> [[NamedLine]] {
        var remaining = words[...]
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
            return split(segment, text: text, at: placed)
        }
    }

    private func split(_ segment: TimedText, text: [Character], at words: [(offset: Int, word: TimedText)]) -> [NamedLine] {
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
        guard runs.count > 1 else {
            let name = runs.first.map(\.name) ?? name(from: segment.start, to: segment.end)
            return [NamedLine(name: name, line: segment)]
        }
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
