/// Where a space belongs in Japanese text.
public enum Spacing {
    /// `text` without the spaces between two Japanese letters, which the model leaves where it writes
    /// down less than was said. Spaces next to Latin letters and digits stay, and so do those in `terms`,
    /// which are written as the user wants them.
    public static func closed(_ text: String, keeping terms: [String] = []) -> String {
        guard text.contains(where: \.isWhitespace) else { return text }
        let letters = Array(text)
        var kept: Set<Int> = []
        for term in terms.map(Array.init) where term.contains(where: \.isWhitespace) && term.count <= letters.count {
            for at in 0...letters.count - term.count where letters[at...].starts(with: term) { kept.formUnion(at..<at + term.count) }
        }
        var result = ""
        var at = 0
        while at < letters.count {
            var next = at
            while next < letters.count, letters[next].isWhitespace { next += 1 }
            if next > at {
                let isInJapanese = at > 0 && next < letters.count && !letters[at - 1].isWestern && !letters[next].isWestern
                if !isInJapanese || kept.contains(at) { result += String(letters[at..<next]) }
                at = next
            } else {
                result.append(letters[at])
                at += 1
            }
        }
        return result
    }

    /// What goes between two lines. No word or mark is added or taken away. Latin words get their
    /// space. A pause inside a sentence shows nothing, and one after a whole sentence without a 。
    /// shows as a wide space, as in subtitles.
    static func joint(_ first: String, _ second: String, pause: Double) -> String {
        let opening = "「『（(【〈《“\"'"
        guard let end = first.last, let start = second.first, !opening.contains(end) else { return "" }
        if start.isPunctuation, !opening.contains(start) { return "" }
        if end.isWestern, start.isWestern || ".,!?;:".contains(end) { return " " }
        return pause >= Passage.shortestPause && Sentence.isWhole(first, before: second) ? "\u{3000}" : ""
    }
}

private extension Character {
    /// Part of a script that puts spaces between words.
    var isWestern: Bool { unicodeScalars.first!.value < 0x250 && (isLetter || isNumber || isPunctuation) }
}
