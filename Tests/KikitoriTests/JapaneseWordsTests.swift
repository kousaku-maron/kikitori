import MeetingCore
import SpeakerCues
import XCTest
@testable import Kikitori

/// The words of macOS, through the names of the final pass.
final class JapaneseWordsTests: XCTestCase {
    func testTheSpeakerDoesNotChangeInsideAWordOrBeforeAParticle() {
        for (first, rest) in [("倉庫の荷物を並", "べました。"), ("新しいカ", "レンダーです。"), ("名札を付け", "てみます。"), ("棚に置いたらし", "いです。")] {
            let cues = [SpeakerCue(start: 0.3, end: 3, who: .person("Aoki"), source: .screen), SpeakerCue(start: 2.3, end: 5, who: .person("Baba"), source: .screen)]
            let words = [TimedText(text: first, start: 0, end: 1.8), TimedText(text: rest, start: 2, end: 3)]
            let chunk = ChunkText(lines: [TimedText(text: first + rest, start: 0, end: 3)], words: words)
            func names(_ divider: WordDivider?) -> [String?] {
                SegmentFilter.place(chunk, offset: 0, namer: SpeakerNamer(cues: cues, divider: divider)).map(\.name)
            }
            XCTAssertEqual(names(nil), ["Aoki", "Baba"], first)
            XCTAssertEqual(names(JapaneseWords.divide), ["Aoki"], first)
        }
    }
}
