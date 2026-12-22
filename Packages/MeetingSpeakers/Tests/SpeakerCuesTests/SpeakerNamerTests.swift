import MeetModel
import XCTest
@testable import SpeakerCues

final class SpeakerNamerTests: XCTestCase {
    private func lit(_ name: String, _ start: Double, _ end: Double, confidence: Double = 1,
                     source: SpeakerCue.Source = .ax) -> SpeakerCue {
        SpeakerCue(start: start, end: end, who: .person(name), confidence: confidence, source: source)
    }

    private func words(_ list: [(String, Double, Double)]) -> [TimedText] {
        list.map { TimedText(text: $0.0, start: $0.1, end: $0.2) }
    }

    func testThePersonLitAloneForMostOfTheWord() {
        let namer = SpeakerNamer(cues: [lit("Aoki", 10, 12), lit("Baba", 12, 14)])
        XCTAssertEqual(namer.name(from: 10, to: 10.4), "Aoki")
        XCTAssertEqual(namer.name(from: 11.3, to: 12), "Baba", "the change is at 11.5: markers light up 0.5 s late")
        XCTAssertEqual(namer.name(from: 9.5, to: 9.9), "Aoki")
        XCTAssertNil(namer.name(from: 13.6, to: 14))
        XCTAssertNil(namer.name(from: 3, to: 4))
        XCTAssertEqual(namer.name(from: 10, to: 10), "Aoki", "a word without a length")
    }

    func testTwoLitAtOnceNameNobody() {
        let namer = SpeakerNamer(cues: [lit("Aoki", 10, 14), lit("Baba", 12, 16)])
        XCTAssertNil(namer.name(from: 12, to: 13))
        XCTAssertEqual(namer.name(from: 10, to: 11), "Aoki")
        XCTAssertEqual(namer.name(from: 14, to: 15), "Baba")
        XCTAssertNil(namer.name(from: 11.3, to: 12.3), "mostly both")
    }

    /// A mark stays on for about a second after the voice, so it is still there when the next person starts.
    func testAMarkThatIsGoingOutYieldsToTheNextPerson() {
        for source in [SpeakerCue.Source.ax, .screen] {
            let namer = SpeakerNamer(cues: [lit("Aoki", 10, 15, source: source), lit("Baba", 14.3, 18, source: source)])
            XCTAssertEqual(namer.name(from: 13, to: 13.7), "Aoki")
            XCTAssertEqual(namer.name(from: 14, to: 14.4), "Baba", "Aoki stopped at about 14, and Baba speaks")
        }
        let alone = SpeakerNamer(cues: [lit("Aoki", 10, 15, source: .screen), lit("Baba", 20, 25, source: .screen)])
        XCTAssertEqual(alone.name(from: 14, to: 14.4), "Aoki", "nobody else is lit, so the last word keeps its name")
    }

    func testTwoWhoReallyTalkAtOnceStillNameNobody() {
        let long = SpeakerNamer(cues: [lit("Aoki", 10, 20, source: .screen), lit("Baba", 13, 23, source: .screen)])
        XCTAssertNil(long.name(from: 14, to: 18))
        let ending = SpeakerNamer(cues: [lit("Aoki", 10, 15, source: .screen), lit("Baba", 12, 15, source: .screen)])
        XCTAssertNil(ending.name(from: 14, to: 14.4), "both are going out")
    }

    func testAFlashDoesNotInterruptSomeoneWhoGoesOnTalking() {
        let namer = SpeakerNamer(cues: [lit("Aoki", 10, 20, source: .screen), lit("Baba", 14, 15.2, source: .screen)])
        XCTAssertEqual(namer.name(from: 13.6, to: 14.6), "Aoki")
    }

    /// The same from the looks at the page: the bars in Aoki's icon end where Baba's begin.
    func testAChangeOfSpeakerSeenOnTheScreen() {
        var tracker = CueTracker()
        var cues: [SpeakerCue] = []
        for i in 0..<100 {
            let speaker = i < 50 ? "Aoki" : "Baba"
            let page = Reading(participants: ["Aoki", "Baba"], speaking: [speaker], bySignal: [.screen: [speaker]], inCall: true,
                               tiles: ["Aoki", "Baba"].map { Tile(name: $0, bounds: nil) }, canTellSpeaking: true, markers: [["\(i)"]])
            cues += tracker.look(page, at: Double(i) * 0.2)
        }
        let namer = SpeakerNamer(cues: tracker.settle(cues + tracker.finish(), duration: 20))
        XCTAssertEqual(namer.name(from: 9, to: 9.4), "Aoki")
        XCTAssertEqual(namer.name(from: 10, to: 10.6), "Baba", "Aoki's mark is held until 11")
        XCTAssertEqual(namer.name(from: 10.6, to: 11.2), "Baba")
    }

    /// Aoki speaks from 0 to 10, and Baba's mark is lit too from 5 to 7. `voices` is who the voices say
    /// speaks then; each has been matched to a person by what they said alone.
    private func bothLit(_ voices: [(String, Double, Double)]) -> SpeakerNamer {
        func voice(_ id: String, _ start: Double, _ end: Double) -> SpeakerCue {
            SpeakerCue(start: start, end: end, who: .voice(id), source: .voice)
        }
        return SpeakerNamer(cues: [
            lit("Aoki", 0.5, 11, source: .screen), lit("Baba", 5.5, 8.2, source: .screen),
            lit("Baba", 20.5, 26, source: .screen), lit("Chiba", 30.5, 46, source: .screen),
            voice("a", 0, 5), voice("a", 7, 10), voice("b", 20, 25), voice("c", 30, 35),
        ] + voices.map { voice($0.0, $0.1, $0.2) })
    }

    private func names(_ namer: SpeakerNamer, _ list: [(String, Double, Double)]) -> [String?] {
        namer.lines(segments: [TimedText(text: list.map(\.0).joined(), start: list[0].1, end: list.last!.2)], words: words(list))[0].map(\.name)
    }

    private let sentence = [("二番目の", 4.0, 4.8), ("案が", 5.2, 6.0), ("短い", 6.0, 6.8), ("です", 7.2, 8.0)]

    func testTheVoiceCarriesASentenceOverTheMarkOfAnother() {
        XCTAssertEqual(names(bothLit([("a", 5, 7)]), sentence), ["Aoki"])
        XCTAssertEqual(names(bothLit([("a", 5, 7)]), Array(sentence.prefix(3))), ["Aoki"])
        XCTAssertEqual(names(bothLit([("a", 5, 7)]), Array(sentence.suffix(2))), ["Aoki"])
    }

    /// Aoki is lit all the time, and the sentence goes on.
    func testWithoutAClearVoiceTheSentenceDecides() {
        XCTAssertEqual(names(bothLit([]), sentence), ["Aoki"], "no voice")
        XCTAssertEqual(names(bothLit([("a", 5, 7), ("b", 5, 7)]), sentence), ["Aoki"], "two voices at once")
        XCTAssertEqual(names(bothLit([("a", 5, 7), ("a", 36, 38)]), sentence), ["Aoki"], "a fifth of the voice is Chiba")
        XCTAssertEqual(names(bothLit([("c", 5, 7)]), sentence), ["Aoki", nil, "Aoki"], "the voice is somebody else's")
    }

    /// Two names for each word: whose mark is lit alone, or nil for two at once.
    private func written(_ list: [(String, String?)], gap: (Int, Double)? = nil, voice: [(String, Int)] = []) -> [NamedLine] {
        var words: [TimedText] = [], cues: [SpeakerCue] = [], at = 100.0
        for (i, word) in list.enumerated() {
            if let gap, gap.0 == i { at += gap.1 }
            words.append(TimedText(text: word.0, start: at, end: at + 0.4))
            for name in word.1.map({ [$0] }) ?? ["Aoki", "Baba"] { cues.append(sure(name, at, at + 0.4)) }
            for (id, index) in voice where index == i { cues.append(SpeakerCue(start: at, end: at + 0.4, who: .voice(id), source: .voice)) }
            at += 0.4
        }
        // Whose voices they are, from when each spoke alone.
        for (i, name) in ["Aoki", "Baba", "Chiba"].enumerated() {
            let from = Double(i) * 10
            cues += [sure(name, from, from + 5), SpeakerCue(start: from, end: from + 5, who: .voice(name), source: .voice)]
        }
        let text = TimedText(text: list.map(\.0).joined(), start: 100, end: at)
        return SpeakerNamer(cues: cues).lines(segments: [text], words: words)[0]
    }
    /// A mark that says `name` spoke then.
    private func sure(_ name: String, _ start: Double, _ end: Double) -> SpeakerCue {
        lit(name, start + Stretch.lead, end + SpeakerCue.Source.ax.afterglow)
    }
    private func shown(_ lines: [NamedLine]) -> [String] { lines.map { "\($0.name ?? "相手"): \($0.line.text)" } }

    func testAPieceOfASentenceTakesTheNameItHangsOn() {
        let lines = written([("受付は", "Aoki"), ("二人で", nil), ("担当", "Aoki"), ("します。", "Aoki")])
        XCTAssertEqual(shown(lines), ["Aoki: 受付は二人で担当します。"], "one line again")
        XCTAssertEqual(lines[0].line.start, 100)
        XCTAssertEqual(lines[0].line.end, 101.6, accuracy: 0.001)
        XCTAssertEqual(shown(written([("受付は", "Aoki"), ("二人です。", nil)])), ["Aoki: 受付は二人です。"])
        XCTAssertEqual(shown(written([("受付は", nil), ("二人です。", "Baba")])), ["Baba: 受付は二人です。"])
    }

    func testAPieceKeepsNoNameWhereItIsNotSure() {
        XCTAssertEqual(shown(written([("受付は", "Aoki"), ("二人で", nil), ("担当", "Baba"), ("します。", "Baba")])),
                       ["Aoki: 受付は", "相手: 二人で", "Baba: 担当します。"], "two people around it")
        XCTAssertEqual(shown(written([("受付は二人です。", "Aoki"), ("机は", nil)])), ["Aoki: 受付は二人です。", "相手: 机は"], "the sentence has ended")
        XCTAssertEqual(shown(written([("受付は", "Aoki"), ("二人で", nil)], gap: (1, 0.6))), ["Aoki: 受付は", "相手: 二人で"], "a pause")
        XCTAssertEqual(shown(written([("受付は", "Aoki"), ("はい、", nil), ("二人です。", "Aoki")])),
                       ["Aoki: 受付は", "相手: はい、", "Aoki: 二人です。"], "a reply may be somebody else's")
        XCTAssertEqual(shown(written([("うん、", "Aoki"), ("机は", nil)])), ["Aoki: うん、", "相手: 机は"], "a reply is no sentence to go on from")
        XCTAssertEqual(shown(written([("受付は", "Aoki"), ("二人で", nil), ("担当", "Baba"), ("します。", "Baba")], gap: (2, 0.7))),
                       ["Aoki: 受付は", "相手: 二人で", "Baba: 担当します。"], "Baba may go on after a breath")
        XCTAssertEqual(shown(written([("受付は", "Chiba"), ("二人です。", nil)])), ["Chiba: 受付は", "相手: 二人です。"], "Chiba is not lit")
        XCTAssertEqual(shown(written([("受付は", "Aoki"), ("二人です。", nil)], voice: [("Chiba", 1)])),
                       ["Aoki: 受付は", "相手: 二人です。"], "Chiba's voice")
        let stranger = SpeakerCue(start: 104.5, end: 109, who: .unnamed, source: .ax)
        XCTAssertEqual(names(SpeakerNamer(cues: [lit("Aoki", 100.5, 105), stranger]), [("受付は", 102, 103), ("二人", 103, 104), ("です。", 104.2, 105)]),
                       ["Aoki", nil], "the mark of somebody whose name cannot be read")
    }

    func testASliverWithAnotherNameGoesBackToItsSentence() {
        XCTAssertEqual(shown(written([("名札は", "Aoki"), ("前の日に", "Aoki"), ("作ります。", "Baba")])), ["Aoki: 名札は前の日に作ります。"])
        XCTAssertEqual(shown(written([("名札", "Baba"), ("は前の日に", "Aoki"), ("作ります。", "Aoki")])), ["Aoki: 名札は前の日に作ります。"])
        XCTAssertEqual(shown(written([("名札は", "Aoki"), ("はい。", "Baba")])), ["Aoki: 名札は", "Baba: はい。"], "a reply")
        XCTAssertEqual(shown(written([("名札は", "Aoki"), ("前の日に", "Aoki"), ("机も", "Baba"), ("運びます。", "Baba")])),
                       ["Aoki: 名札は前の日に", "Baba: 机も運びます。"], "long enough for a mark to be right")
        XCTAssertEqual(shown(written([("名札は", "Aoki"), ("前の日に", "Aoki"), ("作ります。", "Baba")], voice: [("Baba", 2)])),
                       ["Aoki: 名札は前の日に", "Baba: 作ります。"], "Baba's voice")
    }

    /// Most of what the voice gets wrong is a short word that somebody else says over it.
    func testAWordOnItsOwnWhileTwoAreLitKeepsNoName() {
        let namer = bothLit([("a", 5, 7)])
        XCTAssertEqual(names(namer, [("はい", 5.4, 5.8)]), [nil])
        XCTAssertNil(namer.name(from: 5.4, to: 5.8))
    }

    func testOneOnOneNamesEverything() {
        let namer = SpeakerNamer(cues: [lit("Aoki", 0, 60, source: .oneOnOne)])
        XCTAssertEqual(namer.name(from: 300, to: 301), "Aoki")
        XCTAssertFalse(namer.needsWordTimes)
    }

    func testAnotherSourceFillsInAndVoicesWithoutANameAreLeftOut() {
        let namer = SpeakerNamer(cues: [
            lit("Aoki", 10, 12), lit("Baba", 20, 22, source: .screen),
            SpeakerCue(start: 30, end: 32, who: .voice("1"), source: .init(rawValue: "voice")),
        ])
        XCTAssertEqual(namer.name(from: 10, to: 11), "Aoki")
        XCTAssertEqual(namer.name(from: 20, to: 21), "Baba")
        XCTAssertNil(namer.name(from: 30, to: 31))
        XCTAssertTrue(SpeakerNamer(cues: []).isEmpty)
    }

    func testAccessibilityAndTheScreenAreOneLookAtThePage() {
        // Accessibility sees Aoki, and the screen sees Baba, whose camera is on.
        let two = SpeakerNamer(cues: [lit("Aoki", 10, 14), lit("Baba", 12, 16, source: .screen)])
        XCTAssertEqual(two.name(from: 10, to: 11), "Aoki")
        XCTAssertNil(two.name(from: 12, to: 13), "two people, so neither is picked")
        XCTAssertEqual(two.name(from: 14, to: 15), "Baba")
        // Aoki turns the camera on while speaking.
        let one = SpeakerNamer(cues: [lit("Aoki", 10, 12), lit("Aoki", 12, 14, source: .screen)])
        XCTAssertEqual(one.name(from: 11, to: 12), "Aoki")
    }

    func testASegmentIsCutWhereTheSpeakerChanges() {
        let namer = SpeakerNamer(cues: [lit("Aoki", 10.5, 12.5), lit("Baba", 12.5, 15)])
        let segment = TimedText(text: "来週でどうですか？ はい、大丈夫です。", start: 10, end: 14)
        let lines = namer.lines(segments: [segment], words: words([
            ("来週", 10, 10.5), ("で", 10.5, 10.7), ("どう", 10.7, 11.2), ("ですか", 11.2, 11.8),
            ("はい", 12.1, 12.5), ("大丈夫", 12.6, 13.2), ("です", 13.2, 13.6),
        ]))
        XCTAssertEqual(lines, [[
            NamedLine(name: "Aoki", line: TimedText(text: "来週でどうですか？", start: 10, end: 11.8)),
            NamedLine(name: "Baba", line: TimedText(text: "はい、大丈夫です。", start: 12.1, end: 14)),
        ]])
    }

    func testOneSpeakerKeepsTheSegmentAsItIs() {
        let namer = SpeakerNamer(cues: [lit("Aoki", 0, 60)])
        let segments = [TimedText(text: "はい。", start: 1, end: 2), TimedText(text: "はい、そうです。", start: 2, end: 4)]
        let lines = namer.lines(segments: segments, words: words([("はい", 1, 2), ("はい", 2, 3), ("そう", 3, 3.5), ("です", 3.5, 4)]))
        XCTAssertEqual(lines, segments.map { [NamedLine(name: "Aoki", line: $0)] })
    }

    func testNoTextIsLostWhenWordsDoNotMatch() {
        let namer = SpeakerNamer(cues: [lit("Aoki", 0.5, 2.4), lit("Baba", 2.4, 10)])
        let segments = [TimedText(text: "三時に会いましょう", start: 0, end: 4), TimedText(text: "OK, see you", start: 4, end: 6)]
        let lines = namer.lines(segments: segments, words: words([
            ("3", 0, 0.4), ("時", 0.4, 0.8), ("に", 0.8, 1), ("会い", 1, 1.6), ("ましょう", 2.4, 3.8),
            (" OK", 4, 4.4), (",", 4.4, 4.4), (" see", 4.5, 5), (" you", 5, 6),
        ]))
        XCTAssertEqual(lines[0].map(\.line.text), ["三時に会い", "ましょう"])
        XCTAssertEqual(lines[0].map(\.name), ["Aoki", "Baba"])
        XCTAssertEqual(lines[1], [NamedLine(name: "Baba", line: segments[1])])
        // Without any words, the segment is named as a whole.
        XCTAssertEqual(namer.lines(segments: segments, words: []).map { $0.map(\.name) }, [["Baba"], ["Baba"]])
    }
}

/// Voices told apart on the other track, matched to the people the page showed.
final class VoiceMatchTests: XCTestCase {
    private func lit(_ name: String, _ start: Double, _ end: Double) -> SpeakerCue {
        SpeakerCue(start: start, end: end, who: .person(name), source: .ax)
    }

    private func heard(_ id: String, _ start: Double, _ end: Double) -> SpeakerCue {
        SpeakerCue(start: start, end: end, who: .voice(id), source: .voice)
    }

    func testAVoiceKeepsItsNameWhereThePageWasHidden() {
        let namer = SpeakerNamer(cues: [
            lit("Aoki", 0.5, 5.5), lit("Baba", 5.5, 10.5),  // hidden from here on
            heard("1", 0, 5), heard("2", 5, 10), heard("2", 60, 65), heard("1", 65, 70), heard("3", 70, 75),
        ])
        XCTAssertEqual(namer.name(from: 61, to: 62), "Baba")
        XCTAssertEqual(namer.name(from: 66, to: 67), "Aoki")
        XCTAssertNil(namer.name(from: 71, to: 72), "a voice that was never seen")
        XCTAssertNil(namer.name(from: 40, to: 41), "nobody spoke")
        XCTAssertTrue(namer.needsWordTimes)
    }

    func testTwoVoicesCanBeOnePerson() {
        let namer = SpeakerNamer(cues: [lit("Aoki", 0.5, 10.5), heard("1", 0, 5), heard("2", 5, 10), heard("1", 20, 22), heard("2", 22, 24)])
        XCTAssertEqual(namer.name(from: 20, to: 21), "Aoki")
        XCTAssertEqual(namer.name(from: 23, to: 24), "Aoki")
    }

    func testTooLittleOrMixedEvidenceNamesNobody() {
        let short = SpeakerNamer(cues: [lit("Aoki", 0.5, 2.4), heard("1", 0, 5), heard("1", 20, 22)])
        XCTAssertNil(short.name(from: 20, to: 21), "1.9 s")
        let mixed = SpeakerNamer(cues: [lit("Aoki", 0.5, 7.5), lit("Baba", 7.5, 10.5), heard("1", 0, 10), heard("1", 20, 22)])
        XCTAssertNil(mixed.name(from: 20, to: 21), "70%: two people taken for one voice")
        let mostly = SpeakerNamer(cues: [lit("Aoki", 0.5, 8.5), lit("Baba", 8.5, 10.5), heard("1", 0, 10), heard("1", 20, 22)])
        XCTAssertEqual(mostly.name(from: 20, to: 21), "Aoki", "80%")
    }

    func testOnlyMomentsWithOnePersonAndOneVoiceVote() {
        let namer = SpeakerNamer(cues: [
            lit("Aoki", 0.5, 10.5), lit("Baba", 3.5, 10.5),  // both lit from 3 to 10
            heard("1", 0, 10), heard("2", 0, 1.5), heard("1", 20, 22),
        ])
        XCTAssertNil(namer.name(from: 20, to: 21), "1.5 s is left")
    }

    func testTheMarkerWinsOverTheVoice() {
        let namer = SpeakerNamer(cues: [lit("Aoki", 0.5, 10.5), lit("Baba", 10.5, 12.5), heard("1", 0, 12)])
        XCTAssertEqual(namer.name(from: 10.2, to: 11), "Baba")
    }

    func testTwoVoicesAtOnceNameNobodyAndShortPausesBelongToTheVoice() {
        let namer = SpeakerNamer(cues: [
            lit("Aoki", 0.5, 5.5), heard("1", 0, 5),
            heard("1", 20, 22), heard("1", 22.8, 25), heard("9", 24, 26), heard("1", 28, 30), heard("9", 30.1, 30.5), heard("1", 30.8, 33),
        ])
        XCTAssertEqual(namer.name(from: 22.1, to: 22.6), "Aoki")
        XCTAssertNil(namer.name(from: 24.2, to: 24.8), "over a voice nobody was seen with")
        XCTAssertNil(namer.name(from: 26.5, to: 27.5), "too long for a pause")
        XCTAssertNil(namer.name(from: 30.1, to: 30.5), "someone else spoke in the pause")
    }

    func testACorrectedNameGoesWithTheVoice() {
        let cues = [lit("Aoki", 0.5, 5.5), heard("1", 0, 5), heard("1", 20, 22)]
        let renamed = SpeakerLog.renaming("Aoki", to: "Chiba", in: SpeakerLog.encode(cues))
        XCTAssertEqual(SpeakerNamer(cues: SpeakerLog.decode(renamed)).name(from: 20, to: 21), "Chiba")
        // Taken away, the name does not fall to whoever else was lit for a moment of that voice.
        let removed = SpeakerLog.renaming("Aoki", to: nil, in: SpeakerLog.encode(cues + [lit("Baba", 8.5, 11.5), heard("1", 8, 10.5), heard("2", 10.5, 11)]))
        let namer = SpeakerNamer(cues: SpeakerLog.decode(removed))
        XCTAssertNil(namer.name(from: 20, to: 21))
        XCTAssertNil(namer.name(from: 1, to: 2))
        XCTAssertEqual(namer.name(from: 8.5, to: 9.5), "Baba", "the page still says so")
        let onlyAoki = SpeakerLog.decode(SpeakerLog.renaming("Aoki", to: nil, in: SpeakerLog.encode(cues)))
        XCTAssertTrue(SpeakerNamer(cues: onlyAoki).isEmpty)
    }

    func testPeopleToMatch() {
        let page = [lit("Aoki", 0, 5), lit("Baba", 5, 9), lit("Chiba", 9, 10)]
        XCTAssertEqual(SpeakerNamer.peopleToMatch(page), 2, "Chiba was lit for 1 s")
        XCTAssertEqual(SpeakerNamer.peopleToMatch([]), 0)
        XCTAssertEqual(SpeakerNamer.peopleToMatch(page + [heard("1", 0, 5)]), 0, "done already")
        XCTAssertEqual(SpeakerNamer.peopleToMatch(page + [SpeakerCue(start: 0, end: 60, who: .person("Aoki"), source: .oneOnOne)]), 0)
    }
}

final class SpeakerLogTests: XCTestCase {
    func testRoundTripAndShape() {
        let cues = [
            SpeakerCue(start: 12.4, end: 15.234, who: .person("Aoki"), source: .ax),
            SpeakerCue(start: 20, end: 21, who: .voice("2"), confidence: 0.7, source: .init(rawValue: "voice")),
        ]
        let data = SpeakerLog.encode(cues)
        XCTAssertEqual(String(decoding: data, as: UTF8.self), """
        {"end":15.23,"name":"Aoki","source":"ax","start":12.4}
        {"confidence":0.7,"end":21,"source":"voice","start":20,"voice":"2"}

        """)
        XCTAssertEqual(SpeakerLog.decode(data).map(\.who), cues.map(\.who))
    }

    func testACutOffLastLineIsSkipped() {
        let data = Data(#"{"start":1,"end":2,"name":"Aoki","source":"ax","later":true}"#.utf8) + Data("\n{\"start\":3,".utf8)
        XCTAssertEqual(SpeakerLog.decode(data).map(\.name), ["Aoki"])
    }

    func testRenamingLeavesOtherLinesAlone() {
        let other = #"{"name":"Baba",  "start":1,"end":2,"source":"later","extra":[1]}"#
        let data = Data((#"{"start":1,"end":2,"name":"Aoki","source":"ax","extra":7}"# + "\n" + other + "\nnot json\n").utf8)
        XCTAssertEqual(String(decoding: SpeakerLog.renaming("Aoki", to: "Chiba", in: data), as: UTF8.self),
                       #"{"end":2,"extra":7,"name":"Chiba","source":"ax","start":1}"# + "\n" + other + "\nnot json\n")
        XCTAssertEqual(String(decoding: SpeakerLog.renaming("Aoki", to: nil, in: data), as: UTF8.self),
                       #"{"end":2,"extra":7,"source":"ax","start":1}"# + "\n" + other + "\nnot json\n")
        let nameless = SpeakerLog.decode(Data(#"{"end":2,"source":"ax","start":1}"#.utf8) + Data("\n".utf8) + Data(#"{"end":2,"source":"later","start":1}"#.utf8))
        XCTAssertEqual(nameless.map(\.who), [.unnamed], "a nameless line of a source this version does not know is skipped")
    }
}

final class WindowSightTests: XCTestCase {
    private let display = Rect(x: 0, y: 0, w: 1600, h: 1000)
    private let meet = WindowSight.Window(id: 1, bounds: Rect(x: 100, y: 100, w: 800, h: 600))

    private func visible(_ front: [WindowSight.Window], displays: [Rect]? = nil, meet: WindowSight.Window? = nil) -> Bool {
        WindowSight.isVisible(1, onScreen: front + [meet ?? self.meet], displays: displays ?? [display])
    }

    func testCoveredPartlyStaysVisibleAndFullyDoesNot() {
        let left = WindowSight.Window(id: 2, bounds: Rect(x: 0, y: 0, w: 500, h: 1000))
        let right = WindowSight.Window(id: 3, bounds: Rect(x: 500, y: 0, w: 1100, h: 1000))
        XCTAssertTrue(visible([]))
        XCTAssertTrue(visible([left]))
        XCTAssertFalse(visible([left, right]), "two windows cover it together")
        XCTAssertFalse(visible([.init(id: 2, bounds: meet.bounds)]), "a window of the same size")
    }

    func testOnlyWindowsInFrontCover() {
        let big = WindowSight.Window(id: 2, bounds: display)
        XCTAssertTrue(WindowSight.isVisible(1, onScreen: [meet, big], displays: [display]))
    }

    func testOverlaysAndClearWindowsDoNotCover() {
        XCTAssertTrue(visible([.init(id: 2, bounds: display, level: 25), .init(id: 3, bounds: display, alpha: 0.5)]))
    }

    func testMinimizedOnAnotherSpaceOrOffTheDisplays() {
        XCTAssertFalse(WindowSight.isVisible(1, onScreen: [], displays: [display]))
        XCTAssertFalse(visible([], displays: [Rect(x: 2000, y: 0, w: 1000, h: 1000)]))
        XCTAssertTrue(visible([], displays: [Rect(x: 850, y: 0, w: 1000, h: 1000)]), "partly on the second display")
    }
}
