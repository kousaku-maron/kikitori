// Added by kikitori: a custom vocabulary must not cost the pieces their times.

import Foundation
import Testing

@testable import HaasCoreML

/// Lets the ports of haas_asr's tests pass text where the guards take text with times.
extension TimedLine: ExpressibleByStringLiteral {
    public init(stringLiteral text: String) { self.init(untimed: text) }
}

private typealias Piece = (text: String, span: Range<Int>)

private let vocabulary = try! Vocabulary([("Haas", ["ハース"]), ("Third Intelligence", ["サードインテリジェンス"]), ("AI", [])])

private func choose(_ plain: [Piece], _ boosted: [Piece], speech: Bool = true) -> [String] {
    describe(BoostingGuard.choose(plain: TimedLine(pieces: plain) { .plain($0) }, boosted: TimedLine(pieces: boosted) { .boosted($0) },
                                  speech: speech, vocabulary: vocabulary))
}

private func describe(_ line: TimedLine) -> [String] { line.pieces.map { "\($0.text) \($0.start)-\($0.end)" } }

@Test func aCorrectedWordIsOnePieceWithTheTimeOfWhatItReplaced() {
    // The boosted decode runs two frames late, and only the plain times count.
    #expect(choose([("これは", 0..<4), ("は", 4..<6), ("す", 6..<9), ("です", 9..<12)],
                   [("これは", 0..<4), ("ハー", 6..<9), ("ス", 9..<11), ("です", 11..<14)])
        == ["これは 0.0-4.0", "Haas 4.0-9.0", "です 9.0-12.0"])
}

@Test func aWordTheModelAlreadyWroteIsOnePieceToo() {
    let pieces: [Piece] = [("ハー", 0..<3), ("ス", 3..<5), ("と", 6..<7), ("サード", 8..<10), ("インテリ", 10..<14), ("ジェンス", 14..<18), ("。", 18..<18)]
    #expect(choose(pieces, pieces) == ["Haas 0.0-5.0", "と 6.0-7.0", "Third Intelligence 8.0-18.0", "。 18.0-18.0"])
}

@Test func aWordThatStartsInsideAPieceLeavesTheRestItsShareOfTheTime() {
    let pieces: [Piece] = [("のハ", 2..<6), ("ースで", 6..<12)]
    #expect(choose(pieces, pieces) == ["の 2.0-4.0", "Haas 4.0-10.0", "で 10.0-12.0"])
}

@Test func aWordDoesNotTakeThePlaceOfASentence() throws {
    let list = try Vocabulary([("SwiftUI", ["スウィフトユーアイ"])])
    func guarded(_ plain: String, _ boosted: String) -> String { BoostingGuard.guarded(plain: plain, boosted: boosted, vocabulary: list) }
    #expect(guarded("先月の会議はどうなりましたか", "SwiftUI") == "先月の会議はどうなりましたか")  // longer than the word is spoken
    #expect(guarded("先月ですか?", "SwiftUI") == "先月ですか?")  // the end of the sentence would go
    #expect(guarded("スイフトUIです。", "SwiftUIです。") == "SwiftUIです。")
}

/// The model says the end of a listed word over the short word after it, which then is missing.
@Test func aWordLeavesTheShortWordAfterIt() throws {
    let list = try Vocabulary([("Norvexa", ["ノルベクサ"]), ("OLTO", ["オルト"]), ("Mirani", ["ミラニ"]), ("Zentocas", ["ゼントカス"])])
    func guarded(_ plain: String, _ boosted: String) -> String { BoostingGuard.guarded(plain: plain, boosted: boosted, vocabulary: list) }
    #expect(guarded("今日は乗るべくさに送ります", "今日はnorvexa送ります") == "今日はnorvexaに送ります")
    #expect(guarded("乗るべくさ側でも見ます", "norvexaでも見ます") == "norvexa側でも見ます")
    #expect(guarded("乗るべくさ内とか管理画面", "norvexa管理画面") == "norvexa内とか管理画面")
    #expect(guarded("乗るべくさの初期設定", "norvexa 初期設定") == "norvexaの初期設定")  // a space in its place
    #expect(guarded("ノルベクサに送ります", "ノルベクサ送ります") == "ノルベクサに送ります")  // only the short word went
    #expect(guarded("乗るべくさに送ります", "norvexaへ送ります") == "norvexaへ送ります")  // heard as another one
    // Here it is the end of the word itself.
    #expect(guarded("おると、送ります", "olto、送ります") == "olto、送ります")
    #expect(guarded("見らに送ります", "mirani送ります") == "mirani送ります")
    #expect(guarded("前とカスです", "ゼントカスです") == "ゼントカスです")
}

@Test func theShortWordAfterAWordKeepsItsTime() {
    #expect(choose([("ハウス", 0..<6), ("に", 6..<8), ("送る", 9..<12)], [("haas", 0..<8), ("送る", 9..<12)])
        == ["Haas 0.0-6.0", "に 6.0-8.0", "送る 9.0-12.0"])
}

@Test func textWithoutListedWordsKeepsItsPiecesAndTimes() {
    let plain: [Piece] = [(" 今日", 1..<4), ("は", 4..<4), ("晴れ", 7..<9), ("です。", 9..<13)]
    let expected = plain.map { "\($0.text) \(Double($0.span.lowerBound))-\(Double($0.span.upperBound))" }
    #expect(choose(plain, plain) == expected)
    #expect(choose(plain, [(" 今日", 1..<4), ("は", 4..<4), ("ハー", 5..<9), ("です。", 9..<13)]) == expected)  // undone
    #expect(choose(plain, [(" ハース", 1..<4)], speech: false) == expected)
}

@Test func aWordThePlainDecodeLeftOutStaysBetweenItsNeighbours() {
    #expect(choose([("今日の", 0..<4), ("話", 8..<10)], [("今日の", 0..<4), ("ai", 5..<7), ("話", 8..<10)])
        == ["今日の 0.0-4.0", "AI 5.0-7.0", "話 8.0-10.0"])
    #expect(choose([("今日の", 0..<4), ("話", 4..<10)], [("今日の", 0..<4), ("ai", 6..<9), ("話", 9..<12)])
        == ["今日の 0.0-4.0", "AI 4.0-4.0", "話 4.0-10.0"])
}

/// Random decodes that differ, with and without listed words, read whole and as a stream.
@Test func piecesAlwaysJoinToTheTextAndStayInOrder() {
    var random = SplitMix(state: 7)
    let parts = ["ハー", "ス", "ハス", "は", "す", "です", "。", "、", "サードインテリ", "ジェンス", " a", "i", "ai", "東京", "の", "ー", " "]
    func decode(like other: [Piece]? = nil) -> [Piece] {
        var at = 0
        return (0..<Int.random(in: 1...14, using: &random)).map { i in
            let copied = other.flatMap { i < $0.count && Int.random(in: 0..<4, using: &random) > 0 ? $0[i].text : nil }
            let start = at + Int.random(in: 0...3, using: &random)
            at = start + Int.random(in: 0...3, using: &random)
            return (copied ?? parts.randomElement(using: &random)!, start..<at)
        }
    }
    func check(_ line: TimedLine, _ comment: Comment) {
        #expect(line.pieces.map(\.text).joined() == line.string, comment)
        var last = 0.0
        for piece in line.pieces {
            #expect(piece.start >= last && piece.end >= piece.start, comment)
            last = piece.end
        }
    }
    for _ in 0..<3000 {
        let plain = decode(), boosted = decode(like: plain)
        let comment = Comment(rawValue: "\(plain) \(boosted)")
        let a = TimedLine(pieces: plain) { .plain($0) }, b = TimedLine(pieces: boosted) { .boosted($0) }
        let whole = BoostingGuard.choose(plain: a, boosted: b, speech: true, vocabulary: vocabulary)
        #expect(whole.string == BoostingGuard.choose(plain: a.string, boosted: b.string, speech: true, vocabulary: vocabulary), comment)
        check(whole, comment)

        let stream = StreamGuard(vocabulary: vocabulary)
        for frame in stride(from: 4, through: 84, by: 4) {
            let before = stream.text
            stream.update(plain: TimedLine(pieces: plain.filter { $0.span.lowerBound < frame }) { .plain($0) },
                          boosted: TimedLine(pieces: boosted.filter { $0.span.lowerBound < frame }) { .boosted($0) }, speech: true)
            #expect(stream.text.hasPrefix(before), comment)
        }
        stream.finish(plain: a, boosted: b, speech: true)
        check(stream.line, comment)
    }
}

private struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
