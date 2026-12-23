import Foundation

/// A piece of text with its time, in seconds from the start of the audio.
public struct TimedPiece: Sendable, Equatable {
    public var text: String
    public var start: Double
    public var end: Double

    public init(text: String, start: Double, end: Double) {
        (self.text, self.start, self.end) = (text, start, end)
    }
}

/// Text in which every character knows its time, so that a custom vocabulary can put it together
/// from two decodes and still say when each piece was spoken (added by kikitori).
///
/// All times come from the plain decode, the one without the vocabulary. What the vocabulary leaves
/// alone keeps exactly the time it has without one, and what it changes takes over the time of what
/// it replaced, so the pieces stay in order without any correction.
struct TimedLine: Equatable {
    /// What a character belongs to. Neighbours of the same source are one piece.
    enum Source: Equatable {
        /// A piece of the plain or the boosted decode, by its index there.
        case plain(Int), boosted(Int)
        /// The first and the other characters of a listed word, which is always one piece.
        case wordStart, wordRest
    }

    struct Letter: Equatable {
        var scalar: Unicode.Scalar
        var source: Source
        /// In encoder frames from the start of the audio.
        var start: Double
        var end: Double
    }

    private(set) var letters: [Letter] = []

    init() {}

    init(_ letters: some Sequence<Letter>) { self.letters = Array(letters) }

    /// The pieces of a decode. The space at its end goes: punctuation that comes later removes it.
    init(pieces: [(text: String, span: Range<Int>)], source: (Int) -> Source) {
        for (index, piece) in pieces.enumerated() {
            append(Array(piece.text.unicodeScalars), from: Double(piece.span.lowerBound), to: Double(piece.span.upperBound)) { _ in
                source(index)
            }
        }
        while let last = letters.last, last.scalar.properties.isWhitespace { letters.removeLast() }
    }

    /// Text alone, where nobody asks for its times.
    init(untimed text: String) {
        append(Array(text.unicodeScalars), from: 0, to: 0) { _ in .plain(0) }
    }

    var scalars: [Unicode.Scalar] { letters.map(\.scalar) }

    var string: String {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: letters.lazy.map(\.scalar))
        return String(view)
    }

    var pieces: [(text: String, start: Double, end: Double)] {
        var pieces: [(text: String.UnicodeScalarView, start: Double, end: Double)] = []
        for (i, letter) in letters.enumerated() {
            let goesOn = i > 0 && (letter.source == .wordRest || (letter.source != .wordStart && letter.source == letters[i - 1].source))
            if goesOn {
                pieces[pieces.count - 1].text.append(letter.scalar)
                pieces[pieces.count - 1].end = letter.end
            } else {
                pieces.append((String.UnicodeScalarView([letter.scalar]), letter.start, letter.end))
            }
        }
        return pieces.map { (String($0.text), $0.start, $0.end) }
    }

    mutating func append(_ other: some Sequence<Letter>) { letters.append(contentsOf: other) }

    /// Appends `scalars`, sharing the time out evenly among them.
    mutating func append(_ scalars: [Unicode.Scalar], from start: Double, to end: Double, source: (Int) -> Source) {
        let count = Double(scalars.count)
        for (i, scalar) in scalars.enumerated() {
            letters.append(Letter(scalar: scalar, source: source(i), start: start + (end - start) * Double(i) / count,
                                  end: start + (end - start) * Double(i + 1) / count))
        }
    }
}

extension Vocabulary {
    /// `format(_:)` with times: a word takes the time of the text it was found in, and is one piece,
    /// so that no name or line can start inside it.
    func format(_ line: TimedLine) -> TimedLine {
        var out = TimedLine(), last = 0
        for (start, end, written) in find(line.string) {
            out.append(line.letters[last..<start])
            out.append(Array(written.unicodeScalars), from: line.letters[start].start, to: line.letters[end - 1].end) {
                $0 == 0 ? .wordStart : .wordRest
            }
            last = end
        }
        out.append(line.letters[last...])
        return out
    }
}
