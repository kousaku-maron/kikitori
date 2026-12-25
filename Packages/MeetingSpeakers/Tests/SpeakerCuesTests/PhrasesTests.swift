import XCTest
@testable import SpeakerCues

/// Nobody takes over inside a phrase. The pieces are cut as the model cuts them, not at words.
final class PhrasesTests: XCTestCase {
    private typealias Piece = (text: String, name: String?, seconds: Double)

    /// The lines at 100 s, one after another. Each piece says whose mark is on alone, or nil for two at
    /// once. `words` is the text as macOS would divide it, and `pauses` are the seconds before a piece.
    private func shown(_ lines: [[Piece]], words: String, pauses: [Int: Double] = [:]) -> [String] {
        var cues: [SpeakerCue] = [], pieces: [TimedText] = [], segments: [TimedText] = [], at = 100.0
        for line in lines {
            let first = pieces.count
            for piece in line {
                at += pauses[pieces.count] ?? 0
                for name in piece.name.map({ [$0] }) ?? ["Aoki", "Baba"] {
                    cues.append(SpeakerCue(start: at + Stretch.lead, end: at + piece.seconds + SpeakerCue.Source.ax.afterglow, who: .person(name), source: .ax))
                }
                pieces.append(TimedText(text: piece.text, start: at, end: at + piece.seconds))
                at += piece.seconds
            }
            segments.append(TimedText(text: line.map(\.text).joined(), start: pieces[first].start, end: at))
        }
        let divided = words.split(separator: "/").map(String.init)
        let namer = SpeakerNamer(cues: cues) { text in divided.filter { text.contains($0) } }
        return namer.lines(segments: segments, words: pieces).joined().map { "\($0.name ?? "相手"): \($0.line.text)" }
    }

    func testOnePersonSaysAWordAndWhatHangsOnIt() {
        XCTAssertEqual(shown([[("倉庫の", "Aoki", 0.4), ("荷物を", "Aoki", 0.4), ("並", "Aoki", 0.2), ("べてから", nil, 0.6), ("だけ", "Baba", 0.6), ("ど、", "Baba", 0.2)]],
                             words: "倉庫/の/荷物/を/並べ/て/から/だ/けど"),
                       ["Aoki: 倉庫の荷物を並べてからだけど、"])
        XCTAssertEqual(shown([[("新しいカ", "Aoki", 0.8), ("レンダーを", "Baba", 0.6), ("配ります。", "Baba", 0.8)]], words: "新しい/カレンダー/を/配り/ます"),
                       ["Aoki: 新しいカレンダーを", "Baba: 配ります。"], "the rest may be somebody else's")
        XCTAssertEqual(shown([[("名札を付けて", "Aoki", 1), ("みます。", "Baba", 0.6)]], words: "名札/を/付け/て/み/ます"), ["Aoki: 名札を付けてみます。"])
        XCTAssertEqual(shown([[("棚は3", "Aoki", 0.8), ("個です。", "Baba", 0.6)]], words: "棚/は/3/個/です"), ["Aoki: 棚は3個です。"])
    }

    func testTheFirstWordOfASentenceBelongsToWhatComesAfterIt() {
        let before: [Piece] = [("机を並べました。", "Aoki", 2)]
        XCTAssertEqual(shown([before, [("は", "Aoki", 0.3), ("い、", nil, 0.1), ("数え", "Baba", 0.2), ("ました。", nil, 0.3)]],
                             words: "机/を/並べ/まし/た/はい/数え/まし/た", pauses: [1: 0.6]),
                       ["Aoki: 机を並べました。", "Baba: はい、数えました。"], "Aoki's mark was still going out")
        XCTAssertEqual(shown([before, [("あ", "Aoki", 0.2), ("ちらへどうぞ。", nil, 0.6)]], words: "机/を/並べ/まし/た/あちら/へ/どうぞ"),
                       ["Aoki: 机を並べました。", "相手: あちらへどうぞ。"], "nothing says who it was")
        XCTAssertEqual(shown([before, [("椅子も運び", "Aoki", 0.8), ("ます。", nil, 0.3)]], words: "机/を/並べ/まし/た/椅子/も/運び/ます"),
                       ["Aoki: 机を並べました。", "Aoki: 椅子も運びます。"], "Aoki goes on")
    }

    func testWhatMayBeSomebodyElsesStaysApart() {
        XCTAssertEqual(shown([[("うん", "Aoki", 0.4), ("だけど、", "Baba", 0.6), ("机を並べます。", "Baba", 1)]], words: "うん/だ/けど/机/を/並べ/ます"),
                       ["Aoki: うん", "Baba: だけど、机を並べます。"], "a reply is whole")
        XCTAssertEqual(shown([[("机を並べます。", "Aoki", 1)], [("でも、", "Baba", 0.6), ("椅子がない。", "Baba", 1)]], words: "机/を/並べ/ます/でも/椅子/が/ない"),
                       ["Aoki: 机を並べます。", "Baba: でも、椅子がない。"], "the sentence has ended")
        XCTAssertEqual(shown([[("机を並べる", "Aoki", 1), ("か、", "Baba", 0.6), ("椅子を運ぶ。", "Baba", 1)]], words: "机/を/並べる/か/椅子/を/運ぶ", pauses: [1: 0.6]),
                       ["Aoki: 机を並べる", "Baba: か、椅子を運ぶ。"], "a pause")
        XCTAssertEqual(shown([[("椅子を数えましょうか", nil, 1), ("はい、", "Aoki", 0.4), ("奥の机を並べます。", "Aoki", 1)]], words: "椅子/を/数え/ましょう/か/はい/奥/の/机/を/並べ/ます"),
                       ["相手: 椅子を数えましょうか", "Aoki: はい、奥の机を並べます。"], "a question and its answer")
    }
}
