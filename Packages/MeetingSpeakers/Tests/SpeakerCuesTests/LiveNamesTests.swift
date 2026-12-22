import XCTest
@testable import SpeakerCues

/// Aoki speaks until 4, and Baba goes on. The marks are the ones of the screen, 0.3 s late to light up
/// and 1.2 s late to go out.
final class LiveNamesTests: XCTestCase {
    private let words = [("終わり", 1.0, 2.0), ("ました。", 2.0, 3.5), ("次は", 4.2, 5.0), ("何ですか", 5.0, 6.0)]

    private func lit(_ name: String, _ start: Double, _ end: Double = .infinity) -> SpeakerCue {
        SpeakerCue(start: start, end: end, who: .person(name), source: .screen)
    }

    /// The first `count` words as one line.
    private func line(_ count: Int) -> (TimedText, [TimedText]) {
        let said = words.prefix(count).map { TimedText(text: $0.0, start: $0.1, end: $0.2) }
        return (TimedText(text: said.map(\.text).joined(), start: 1, end: said.last!.end), said)
    }

    private func show(_ names: inout LiveNames, _ count: Int, ended: Bool = false, _ cues: [SpeakerCue], at time: Double) -> [String] {
        let (text, said) = line(count)
        return names.lines(of: text, words: said, hasEnded: ended, cues: cues, watched: time).map { "\($0.name ?? "相手") \($0.line.text)" }
    }

    func testALineThatGrowsIsCutWhereTheSpeakerChanges() {
        var names = LiveNames()
        XCTAssertEqual(show(&names, 1, [], at: 1.2), ["相手 終わり"], "the text does not wait for the mark")
        XCTAssertEqual(show(&names, 2, [lit("Aoki", 1.3)], at: 4.2), ["Aoki 終わりました。"])
        XCTAssertEqual(show(&names, 4, ended: true, [lit("Aoki", 1.3, 5.2), lit("Baba", 4.5)], at: 7), ["Aoki 終わりました。", "Baba 次は何ですか"])
    }

    func testAnEndedLineKeepsItsNamesOnceTheMarksCannotChange() {
        let turns = [lit("Aoki", 1.3, 5.2), lit("Baba", 4.5)]
        var names = LiveNames()
        XCTAssertEqual(show(&names, 4, ended: true, [lit("Aoki", 1.3), lit("Baba", 4.5)], at: 6.1).last, "相手 次は何ですか", "both are lit")
        XCTAssertFalse(names.isSettled(line(4).0))
        XCTAssertEqual(show(&names, 4, ended: true, turns, at: 7.3).last, "Baba 次は何ですか")
        XCTAssertTrue(names.isSettled(line(4).0))
        XCTAssertEqual(show(&names, 4, ended: true, [], at: 60).last, "Baba 次は何ですか")
    }

    /// Both are lit until 2, and Baba says 「なるほど、」 and goes on. While the line grows, its last
    /// words may become more than a reply, so what was one bubble is not cut and joined again.
    func testAReplyThatGoesOnDoesNotCutTheLineForAMoment() {
        let said = [("受付は", 1.0, 1.8), ("なるほど、", 2.1, 2.6), ("二人", 2.6, 3.2)].map { TimedText(text: $0.0, start: $0.1, end: $0.2) }
        let cues = [lit("Aoki", 0.5, 3.2), lit("Baba", 1.2)]
        func show(_ count: Int, ended: Bool) -> [String] {
            var names = LiveNames()
            let words = Array(said.prefix(count)), text = words.map(\.text).joined()
            return names.lines(of: TimedText(text: text, start: 1, end: words.last!.end), words: words, hasEnded: ended, cues: cues, watched: 4)
                .map { "\($0.name ?? "相手") \($0.line.text)" }
        }
        XCTAssertEqual(show(2, ended: false), ["Baba 受付はなるほど、"])
        XCTAssertEqual(show(3, ended: false), ["Baba 受付はなるほど、二人"])
        XCTAssertEqual(show(2, ended: true), ["相手 受付は", "Baba なるほど、"], "it was only a reply")
    }

    func testTheSameNamesAsTheFinalPass() {
        let turns = [lit("Aoki", 1.3, 5.2), lit("Baba", 4.5, 7.2)]
        var names = LiveNames()
        let (text, said) = line(4)
        XCTAssertEqual(names.lines(of: text, words: said, hasEnded: true, cues: turns, watched: 9),
                       SpeakerNamer(cues: turns).lines(segments: [text], words: said)[0])
    }

    func testALineWithoutWordTimesNeedsOnePersonForMostOfIt() {
        func name(_ cues: [SpeakerCue]) -> String? {
            var names = LiveNames()
            let line = TimedText(text: "終わりました。次は何ですか", start: 1, end: 6)
            return names.lines(of: line, words: [], hasEnded: true, cues: cues, watched: 9)[0].name
        }
        XCTAssertEqual(name([lit("Aoki", 1.3, 7.2)]), "Aoki")
        XCTAssertEqual(name([lit("Aoki", 1.3, 6.2), lit("Baba", 5.5, 7.2)]), "Aoki", "Baba has only the end")
        XCTAssertNil(name([lit("Aoki", 1.3, 5.2), lit("Baba", 4.5, 7.2)]), "it cannot be cut")
        XCTAssertNil(name([lit("Aoki", 1.3, 2.5)]), "lit too short to speak for the line")
        XCTAssertNil(name([]))
    }
}
