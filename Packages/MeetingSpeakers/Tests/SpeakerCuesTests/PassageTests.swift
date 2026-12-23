import XCTest
@testable import SpeakerCues

final class PassageTests: XCTestCase {
    private func me(_ start: Double, _ end: Double, _ text: String = "はい。") -> SpokenLine {
        SpokenLine(isMine: true, name: nil, start: start, end: end, text: text)
    }
    private func other(_ start: Double, _ end: Double, _ text: String = "はい。", name: String? = nil) -> SpokenLine {
        SpokenLine(isMine: false, name: name, start: start, end: end, text: text)
    }
    private func lit(_ name: String, _ start: Double, _ end: Double) -> SpeakerCue {
        SpeakerCue(start: start, end: end, who: .person(name), source: .ax)
    }
    private func heard(_ voice: String, _ start: Double, _ end: Double) -> SpeakerCue {
        SpeakerCue(start: start, end: end, who: .voice(voice), source: .voice)
    }
    private func groups(_ lines: [SpokenLine], _ cues: [SpeakerCue] = []) -> [Range<Int>] { Passage.join(lines, cues: cues).map(\.lines) }

    func testLinesOfOnePersonJoinUntilSomebodyElseSpeaks() {
        XCTAssertEqual(groups([me(0, 2), me(3, 5), other(5, 6), me(6, 8), me(8, 9)]), [0..<2, 2..<3, 3..<5])
        XCTAssertEqual(groups([other(0, 2, name: "A"), other(2, 4, name: "A"), other(4, 6, name: "B")]), [0..<2, 2..<3])
    }

    func testANameAndNoNameNeverJoin() {
        XCTAssertEqual(groups([other(0, 2, name: "A"), other(2, 4), other(4, 6, name: "A")], [lit("A", 0, 7)]), [0..<1, 1..<2, 2..<3])
    }

    func testALongPauseStartsAPassageThatIsNotAContinuation() {
        XCTAssertEqual(groups([me(0, 2), me(6.9, 8)]), [0..<2])
        let passages = Passage.join([me(0, 2), me(7, 8)])
        XCTAssertEqual(passages.map(\.lines), [0..<1, 1..<2])
        XCTAssertEqual(passages.map(\.continues), [false, false])
    }

    func testALongTalkBreaksAtASentenceOrElseAtTheLimit() {
        func talk(_ letters: Int, _ end: String) -> [SpokenLine] {
            (0..<9).map { me(Double($0) * 10, Double($0) * 10 + 10, String(repeating: "あ", count: letters - 1) + end) }
        }
        let sentences = Passage.join(talk(50, "。"))
        XCTAssertEqual(sentences.map(\.lines), [0..<4, 4..<8, 8..<9], "200 letters, then the next one")
        XCTAssertEqual(sentences.map(\.continues), [false, true, true])
        XCTAssertEqual(groups(talk(50, "、")), [0..<6, 6..<9], "no sentence ends, so 300 letters")
    }

    func testOthersWithoutNamesStayApartWhenTheCuesDisagree() {
        let lines = [other(0, 4), other(4, 8), other(8, 12)]
        XCTAssertEqual(groups(lines), [0..<3], "nothing says that they differ")
        XCTAssertEqual(groups(lines, [heard("1", 0, 8), heard("2", 8, 12)]), [0..<2, 2..<3])
        XCTAssertEqual(groups(lines, [lit("A", 0.5, 4.8), lit("B", 4.5, 13)]), [0..<1, 1..<3], "a marker lags")
        XCTAssertEqual(groups(lines, [lit("A", 0, 4), lit("B", 8.5, 13)]), [0..<2, 2..<3], "across a line without cues")
        XCTAssertEqual(groups(lines, [lit("A", 0, 13), lit("B", 0, 4.5)]), [0..<3], "A may have said all of it")
        XCTAssertEqual(groups(lines, [lit("A", 0, 13), lit("B", 0, 4.5), lit("C", 4.5, 13)]), [0..<3])
        XCTAssertEqual(groups(lines, [lit("A", 0, 4), heard("1", 4, 12)]), [0..<3], "a name and a voice cannot be compared")
        XCTAssertEqual(groups(lines, [SpeakerCue(start: 0.5, end: 4.5, who: .unnamed, source: .ax), lit("B", 4.5, 13)]), [0..<1, 1..<3])
        XCTAssertEqual(groups([me(0, 4), me(4, 8)], [lit("A", 0, 4), lit("B", 4.5, 8)]), [0..<2], "cues are about the others")
    }

    /// A's mark is still on while B answers.
    func testAShortAnswerIsNotTakenForTheOneBefore() {
        let lines = [other(0, 4), other(4.2, 5.2)]
        XCTAssertEqual(groups(lines, [lit("A", 0.4, 5.2), lit("B", 4.7, 6.2)]), [0..<1, 1..<2])
        XCTAssertEqual(groups(lines, [lit("A", 0.4, 5.2)]), [0..<2], "nobody else was lit")
    }

    func testAfterALongTalkTheCuesStillCount() {
        let long = String(repeating: "あ", count: 199) + "。"
        let passages = Passage.join([other(0, 20, long), other(20, 24), other(24, 28)], cues: [heard("1", 0, 24), heard("2", 24, 28)])
        XCTAssertEqual(passages.map(\.lines), [0..<1, 1..<2, 2..<3])
        XCTAssertEqual(passages.map(\.continues), [false, true, false])
    }

    func testJointsReadNaturallyAndKeepEveryWord() {
        func join(_ a: String, _ b: String, pause: Double = 1) -> String { a + Spacing.joint(a, b, pause: pause) + b }
        XCTAssertEqual(join("始めます。", "次は印刷です。"), "始めます。次は印刷です。")
        XCTAssertEqual(join("当日の朝は、", "8時です"), "当日の朝は、8時です")
        XCTAssertEqual(join("印刷は", "木曜日です", pause: 0.1), "印刷は木曜日です")
        XCTAssertEqual(join("そうですね", "次は印刷です"), "そうですね　次は印刷です")
        XCTAssertEqual(join("印刷ですよね", "机も運びます"), "印刷ですよね　机も運びます")
        XCTAssertEqual(join("印刷は", "木曜日です", pause: 3), "印刷は木曜日です", "a pause inside a sentence")
        XCTAssertEqual(join("印刷です", "けど、木曜日です"), "印刷ですけど、木曜日です", "it goes on")
        XCTAssertEqual(join("印刷は", "PDF です"), "印刷はPDF です")
        XCTAssertEqual(join("印刷です", "。次は"), "印刷です。次は")
        XCTAssertEqual(join("release", "notes", pause: 0), "release notes")
        XCTAssertEqual(join("It works.", "次は"), "It works. 次は")
        XCTAssertEqual(join("version", "2", pause: 0), "version 2")
        XCTAssertEqual(join("それは「", "印刷」です"), "それは「印刷」です")
        XCTAssertEqual(join("印刷です", "「木曜日」です", pause: 0), "印刷です「木曜日」です")
    }

    func testJapaneseHasNoSpacesInside() {
        XCTAssertEqual(Spacing.closed("印刷は 木曜日で、　机も 運びます。"), "印刷は木曜日で、机も運びます。")
        XCTAssertEqual(Spacing.closed("release notes を 印刷"), "release notes を印刷")
        XCTAssertEqual(Spacing.closed("version 2 です"), "version 2 です")
        XCTAssertEqual(Spacing.closed("印刷は 青木 一郎さん と 机を運びます", keeping: ["青木 一郎"]), "印刷は青木 一郎さんと机を運びます")
        XCTAssertEqual(Spacing.closed(" 印刷 "), " 印刷 ")
        XCTAssertEqual(Spacing.closed(""), "")
    }

    /// While recording, the last line of a track grows and new ones follow. What is above must stay.
    func testNothingAboveTheGrowingLineChanges() {
        var lines: [SpokenLine] = []
        var before: [Passage] = []
        for index in 0..<40 {
            let start = Double(index) * 4
            let isMine = index % 9 > 6
            for letters in stride(from: 5, through: 60, by: 11) {
                let line = SpokenLine(isMine: isMine, name: nil, start: start, end: start + Double(letters) / 20,
                                      text: String(repeating: "あ", count: letters) + (letters == 60 && index % 2 == 0 ? "。" : ""))
                if letters == 5 { lines.append(line) } else { lines[index] = line }
                let now = Passage.join(lines)
                XCTAssertEqual(Array(now.prefix(max(before.count - 1, 0))), Array(before.dropLast()))
                XCTAssertTrue(now.count >= before.count)
                if let last = before.last { XCTAssertTrue(now[before.count - 1].text.hasPrefix(last.text)) }
                before = now
            }
        }
        XCTAssertGreaterThan(before.count, 9)
    }

    /// Each passage, and below it who replied: 「受付は二人です。机も運びます。 / A: うん。」.
    private func over(_ lines: [SpokenLine]) -> [String] {
        Passage.join(lines, overReplies: true).map { passage in
            ([passage.text] + passage.replies.map { "\(lines[$0.lines.lowerBound].isMine ? "me" : lines[$0.lines.lowerBound].name ?? "?"): \($0.text)" })
                .joined(separator: " / ")
        }
    }

    func testAReplyDoesNotEndWhatItFallsInto() {
        let lines = [me(0, 4, "受付は二人です。"), other(4.1, 4.5, "うん。", name: "A"), me(4.6, 8, "机も運びます。"),
                     other(8, 8.4, "はい、"), other(8.4, 8.8, "はい。"), me(9, 12, "以上です。")]
        XCTAssertEqual(over(lines), ["受付は二人です。机も運びます。以上です。 / A: うん。 / ?: はい、はい。"])
        XCTAssertEqual(Passage.join(lines, overReplies: true)[0].lines, 0..<6)
        XCTAssertEqual(Passage.join(lines).count, 5, "the Markdown and what others read keep them apart")
        XCTAssertEqual(over([other(0, 4, "受付は二人です。", name: "A"), me(4.1, 4.5), other(4.6, 8, "机も運びます。", name: "A")]),
                       ["受付は二人です。机も運びます。 / me: はい。"])
    }

    func testWhatIsMoreThanAReplyInPassingStaysABubble() {
        func three(_ first: String, _ reply: String, gap: Double = 0.1) -> Int {
            over([me(0, 4, first), other(4.1, 4.5, reply, name: "A"), me(4.5 + gap, 9, "机も運びます。")]).count
        }
        XCTAssertEqual(three("受付は二人です。", "はい。"), 1)
        XCTAssertEqual(three("受付は二人ですか？", "はい。"), 3, "an answer")
        XCTAssertEqual(three("受付は二人でいいですか、", "はい。"), 3, "a question without its mark")
        XCTAssertEqual(three("受付は二人とか、", "はい。"), 1)
        XCTAssertEqual(three("受付は二人です。", "はい、二人です。"), 3)
        XCTAssertEqual(three("受付は二人です。", "いや。"), 3, "a no")
        XCTAssertEqual(three("受付は二人です。", "はい。", gap: 4.6), 3, "a pause of five seconds")
    }

    func testAReplyNeedsTheSamePersonAroundIt() {
        XCTAssertEqual(over([other(0, 4, "受付は二人です。", name: "A"), me(4, 4.4), other(4.5, 8, "机も運びます。", name: "B")]).count, 3)
        XCTAssertEqual(over([other(0, 4, "受付は二人です。"), me(4, 4.4), other(4.5, 8, "机も運びます。")]).count, 3, "they may be two people")
        XCTAssertEqual(over([me(0, 4, "受付は二人です。"), other(4, 4.4, name: "A"), other(4.4, 4.8, name: "B"), me(5, 8, "机も運びます。")]).count, 4,
                       "two others in a row")
    }

    func testMyOwnShortLineIsNoReplyToMe() {
        let long = String(repeating: "あ", count: 199) + "。"
        XCTAssertEqual(over([me(0, 20, long), me(20, 21), me(21, 24, "机も運びます。")]), [long, "はい。机も運びます。"])
    }

    func testAReplyAfterALongTalkStaysAboveWhereItGoesOn() {
        let long = String(repeating: "あ", count: 199) + "。"
        let passages = Passage.join([me(0, 20, long), other(20, 20.4), me(21, 24, "机も運びます。")], overReplies: true)
        XCTAssertEqual(passages.map(\.lines), [0..<2, 2..<3])
        XCTAssertEqual(passages.map(\.continues), [false, true])
        XCTAssertEqual(passages.map(\.replies.count), [1, 0])
    }

    /// What is still being written may become more than a reply, so it moves only when it cannot.
    func testAReplyThatStillGrowsWaits() {
        let before = me(0, 4, "受付は二人です。"), next = me(4.6, 8, "机も運びます。")
        XCTAssertEqual(over([before, other(4.1, 5.2), next]).count, 3)
        XCTAssertEqual(over([before, other(4.1, 5.0), next]).count, 1)
    }
}
