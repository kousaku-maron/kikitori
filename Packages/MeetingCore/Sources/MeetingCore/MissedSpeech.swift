import SpeakerCues

/// Fills the places of a transcribed chunk where somebody spoke and the model wrote nothing.
///
/// In a long stretch the model leaves out some sentences, often the quiet ones. It hears many of them
/// when it gets only that place. But then it also writes the words beside the place again, and
/// sometimes a word over a noise. So only what is new counts, and only when the model writes it twice.
/// experiments/missed-speech has the measurements behind the numbers here.
public enum MissedSpeech {
    /// Gives the pieces the model writes for a part of the chunk. All times are from the start of the chunk.
    public typealias Listen = (Range<Double>) async throws -> [TimedText]

    /// Without text for less than this, people only breathe or think.
    static let shortest = 0.8
    /// A longer place does not fit the model's short window, which takes a fifth of the time, and is mostly noise.
    static let longest = 8.0
    /// Seconds with sound in the place. Less is a cough, or the edges of the words beside it.
    static let leastSpeech = 0.8
    /// Seconds to hear before and after the place, the first time and the second. With more, louder
    /// voices beside it hide a quiet one again.
    static let reaches = [1.0, 0.5]
    /// How much of the second text must be that of the first. Over a noise the model writes something else.
    static let agreement = 0.5
    /// New text with this much of the words beside it is those words again.
    static let repetition = 0.75
    /// Fewer different letters are laughter, 「うん」, or the rest of a word.
    static let leastLetters = 3
    /// Nobody speaks faster than this. Text with less time was said beside the place, not in it.
    static let shortestLetter = 0.075

    /// `pieces` with what was missed, in order of time. `speech` says for each `frame` seconds of the
    /// chunk whether there is sound. When `listen` fails, the text stays as it is from there on.
    public static func filled(_ pieces: [TimedText], speech: [Bool], frame: Double, listen: Listen) async -> (pieces: [TimedText], error: Error?) {
        var result = pieces
        do {
            for gap in gaps(in: pieces, speech: speech, frame: frame) {
                let duration = Double(speech.count) * frame
                func heard(_ reach: Double) async throws -> [TimedText] {
                    let range = max(gap.time.lowerBound - reach, 0)..<min(gap.time.upperBound + reach, duration)
                    return added(try await listen(range), to: pieces, in: gap, reach: reach)
                }
                let first = try await heard(reaches[0])
                guard isWorthAdding(first, to: pieces, in: gap) else { continue }
                guard isSame(first, try await heard(reaches[1])) else { continue }
                result.insert(contentsOf: first, at: gap.index + result.count - pieces.count)
            }
        } catch {
            return (result, error)
        }
        return (result, nil)
    }

    /// A place without text, before the piece at `index`.
    struct Gap: Equatable {
        var time: Range<Double>
        var index: Int
    }

    static func gaps(in pieces: [TimedText], speech: [Bool], frame: Double) -> [Gap] {
        var found: [Gap] = []
        var end = 0.0
        for (index, start) in (pieces.map(\.start) + [Double(speech.count) * frame]).enumerated() {
            if start - end >= shortest, start - end <= longest {
                let frames = speech[min(Int(end / frame), speech.count)..<min(Int(start / frame), speech.count)]
                if Double(frames.filter { $0 }.count) * frame >= leastSpeech { found.append(Gap(time: end..<start, index: index)) }
            }
            if index < pieces.count { end = max(end, pieces[index].end) }
        }
        return found
    }

    /// The part of `heard` that is between the words before the gap and those after it. The model gives
    /// words slightly different times in each listening, so the letters say which words those are.
    static func added(_ heard: [TimedText], to pieces: [TimedText], in gap: Gap, reach: Double) -> [TimedText] {
        let near = (gap.time.lowerBound - reach - 0.5)...(gap.time.upperBound + reach + 0.5)
        let before = letters(pieces[..<gap.index].filter { near.contains($0.start) })
        let after = letters(pieces[gap.index...].filter { near.contains($0.end) })
        let all = heard.enumerated().flatMap { index, piece in piece.text.map { (piece: index, character: $0) } }
        let places = all.indices.filter { isLetter(all[$0].character) }
        let text = places.map { Character(all[$0].character.lowercased()) }
        let isInGap = places.map { place in
            let piece = heard[all[place].piece]
            return gap.time.lowerBound - 0.3 <= (piece.start + piece.end) / 2 && (piece.start + piece.end) / 2 <= gap.time.upperBound + 0.3
        }
        let costBefore = costs(of: text, endingLike: before)
        let costAfter = Array(costs(of: text.reversed(), endingLike: after.reversed()).reversed())
        var best = (cost: Int.max, range: 0..<0)
        for from in 0...text.count {
            for to in from...text.count {
                if to > from, !isInGap[to - 1] { break }
                let cost = costBefore[from] + costAfter[to]
                if cost < best.cost || (cost == best.cost && to - from < best.range.count) { best = (cost, from..<to) }
            }
        }
        guard !best.range.isEmpty else { return [] }

        var last = places[best.range.upperBound - 1]
        // Its own 「。」 comes along, unless the text has one there.
        let hasOwn = pieces.indices.contains(gap.index) && pieces[gap.index].text.first.map { !isLetter($0) && !$0.isWhitespace } == true
        while !hasOwn, last + 1 < all.count, !isLetter(all[last + 1].character), !all[last + 1].character.isWhitespace { last += 1 }
        let chosen = Dictionary(grouping: all[places[best.range.lowerBound]...last], by: \.piece)
        return chosen.keys.sorted().map { index in
            func inside(_ time: Double) -> Double { min(max(time, gap.time.lowerBound), gap.time.upperBound) }
            return TimedText(text: String(chosen[index]!.map(\.character)), start: inside(heard[index].start), end: inside(heard[index].end))
        }
    }

    /// For each number of the first letters of `text`, how many letters differ from the end of `model`,
    /// wherever in `model` they begin.
    private static func costs(of text: [Character], endingLike model: [Character]) -> [Int] {
        var row = Array(0...text.count)
        for letter in model {
            var next = [0]
            for (i, other) in text.enumerated() { next.append(min(row[i] + (letter == other ? 0 : 1), row[i + 1] + 1, next[i] + 1)) }
            row = next
        }
        return row
    }

    static func isWorthAdding(_ added: [TimedText], to pieces: [TimedText], in gap: Gap) -> Bool {
        let text = letters(added)
        guard Set(text).count >= leastLetters, SegmentFilter.lettersBesideFillers(added.map(\.text).joined()) >= leastLetters else { return false }
        guard let start = added.first?.start, let end = added.last?.end, end - start >= shortestLetter * Double(text.count) else { return false }
        let before = letters(pieces[..<gap.index].suffix(16)).suffix(text.count + 4)
        let after = letters(pieces[gap.index...].prefix(16)).prefix(text.count + 4)
        return [Array(before), Array(after)].allSatisfy { Double(common(text, $0)) < repetition * Double(text.count) }
    }

    static func isSame(_ first: [TimedText], _ second: [TimedText]) -> Bool {
        let (a, b) = (letters(first), letters(second))
        return Double(common(a, b)) >= agreement * Double(max(a.count, b.count))
    }

    /// How many letters the two have in common, in the same order.
    private static func common(_ a: [Character], _ b: [Character]) -> Int {
        var row = [Int](repeating: 0, count: b.count + 1)
        for x in a {
            var next = [0]
            for (i, y) in b.enumerated() { next.append(x == y ? row[i] + 1 : max(row[i + 1], next[i])) }
            row = next
        }
        return row[b.count]
    }

    private static func letters(_ pieces: some Sequence<TimedText>) -> [Character] {
        pieces.flatMap { $0.text.lowercased().filter(isLetter) }
    }

    private static func isLetter(_ character: Character) -> Bool { character.isLetter || character.isNumber }
}
