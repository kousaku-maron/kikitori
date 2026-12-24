// Added by kikitori: a listed word is also found where the text only sounds like it.
import Foundation

/// Finds listed words by their sound. The model writes a name it does not know as everyday words that
/// sound alike, in many ways, and a reading matched letter by letter finds only the one it spells.
///
/// The words around a match stay: it starts and ends between two words of the text.
struct SoundMatcher {
    private struct Target {
        let written: String
        let sound: [UInt8]
        /// How far from it a text may sound, in half letters.
        let budget: Int
    }

    private let vocabulary: Vocabulary
    private let targets: [Target]
    private let longest: Int

    /// Only readings in kana say how a word sounds. The others are spellings, which `Vocabulary` finds.
    init(_ vocabulary: Vocabulary) {
        self.vocabulary = vocabulary
        targets = vocabulary.words.flatMap { word in
            Set((word.readings + [word.written]).filter(Sound.isKana).map(Sound.of)).filter { $0.count >= 3 }
                .map { Target(written: word.written, sound: $0, budget: Self.budget($0.count)) }
        }
        longest = targets.map { $0.sound.count + $0.budget / 2 }.max() ?? 0
    }

    /// A short word sounds like too many others to be anything but itself.
    private static func budget(_ letters: Int) -> Int {
        switch letters {
        case ..<5: 0
        case 5: 2
        case 6...8: 4
        default: letters * 6 / 10
        }
    }

    /// The pieces with each match as one piece in its written form, which takes the time of what it replaces.
    func written(_ pieces: [TimedPiece]) -> [TimedPiece] {
        guard !targets.isEmpty else { return pieces }
        var line = TimedLine()
        for (i, piece) in pieces.enumerated() { line.append(Array(piece.text.unicodeScalars), from: piece.start, to: piece.end) { _ in .plain(i) } }
        let letters = line.letters
        var out = TimedLine(), last = 0
        for match in find(line.string) {
            let inside = letters[match.range]
            // What two people say, or one after a pause, is not one word.
            guard !zip(inside, inside.dropFirst()).contains(where: { $1.start - $0.end >= 1 }) else { continue }
            out.append(letters[last..<match.range.lowerBound])
            out.append(Array(match.written.unicodeScalars), from: inside.first!.start, to: inside.last!.end) { $0 == 0 ? .wordStart : .wordRest }
            last = match.range.upperBound
        }
        guard last > 0 else { return pieces }
        out.append(letters[last...])
        return out.pieces.map { TimedPiece(text: $0.text, start: $0.start, end: $0.end) }
    }

    /// Where `text` sounds like a listed word and does not spell one, in Unicode scalar offsets.
    func find(_ text: String) -> [(range: Range<Int>, written: String)] {
        let words = Sound.words(of: text), spelled = vocabulary.find(text)
        var found: [(range: Range<Int>, written: String, share: Double)] = []
        for first in words.indices {
            var heard: [[UInt8]] = [[]]
            for last in first..<words.count {
                if last > first, words[last - 1].range.upperBound != words[last].range.lowerBound { break }
                heard = heard.flatMap { before in words[last].sounds.map { before + $0 } }
                guard let least = heard.map(\.count).min(), least <= longest else { break }  // no sound at all: a sign or a number
                let range = words[first].range.lowerBound..<words[last].range.upperBound
                if spelled.contains(where: { $0.start < range.upperBound && $0.end > range.lowerBound }) { break }
                for target in targets {
                    guard let distance = heard.compactMap({ Sound.distance($0, target.sound, atMost: target.budget) }).min(),
                          accepts(words[first...last], as: target, distance: distance) else { continue }
                    found.append((range, target.written, Double(distance) / Double(target.sound.count)))
                }
            }
        }
        // The closest first, and of two as close the longer one.
        found.sort { ($0.share, $1.range.count, $0.range.lowerBound) < ($1.share, $0.range.count, $1.range.lowerBound) }
        return found.reduce(into: [(range: Range<Int>, written: String)]()) { kept, one in
            if !kept.contains(where: { $0.range.overlaps(one.range) }) { kept.append((one.range, one.written)) }
        }.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    private func accepts(_ words: ArraySlice<Sound.Word>, as target: Target, distance: Int) -> Bool {
        if target.sound.count < 5 { return words.allSatisfy { $0.script == .foreign } }
        // An everyday word that sounds the same, 「聞き取り」 for kikitori.
        if words.count == 1, words.first!.script == .japanese { return false }
        // A particle at either end is most often not a part of the name.
        let atTheEnds = [words.first!, words.last!]
        return distance <= 1 || !atTheEnds.contains { $0.isKana && $0.script == .japanese && $0.range.count <= 2 }
    }
}
