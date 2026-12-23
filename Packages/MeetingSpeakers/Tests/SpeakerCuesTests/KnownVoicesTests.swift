import XCTest
@testable import SpeakerCues

/// Names checked by the sound. Each person sounds like one direction, and a doubtful voice lies between.
final class KnownVoicesTests: XCTestCase {
    private let aoki: [Float] = [1, 0, 0], baba: [Float] = [0, 1, 0], chiba: [Float] = [0, 0, 1]
    /// A little like Baba, and like nobody else.
    private let likeBaba: [Float] = [0, 0.4, -0.9165]

    /// The names of the words of one line at 100 s, 0.8 s each. Each says whose marks are on and how it
    /// sounds: nil is too short to tell. Before that everybody spoke alone, `samples` times.
    private func names(_ list: [(text: String, lit: [String], sound: [Float]?)], samples: Int = 3, oneOnOne: Bool = false) -> [String] {
        var cues: [SpeakerCue] = [], sounds: [(end: Double, sound: [Float]?)] = []
        func mark(_ name: String, _ start: Double, _ end: Double) {
            cues.append(SpeakerCue(start: start + Stretch.lead, end: end + SpeakerCue.Source.ax.afterglow, who: .person(name), source: .ax))
        }
        for (name, sound) in [("Aoki", aoki), ("Baba", baba), ("Chiba", chiba)] {
            for _ in 0..<samples {
                let start = sounds.last?.end ?? 0
                mark(name, start, start + 4)
                sounds.append((start + 6, sound))
            }
        }
        if oneOnOne { cues = [SpeakerCue(start: 0, end: 200, who: .person("Aoki"), source: .oneOnOne)] }
        sounds.append((100, nil))
        var words: [TimedText] = []
        for word in list {
            let start = sounds.last!.end, end = start + 0.8
            words.append(TimedText(text: word.text, start: start, end: end))
            for name in word.lit where !oneOnOne { mark(name, start, end) }
            sounds.append((end, word.sound))
        }
        let voices = KnownVoices(cues: cues) { start, end in sounds.first { (start + end) / 2 < $0.end }?.sound }
        let line = TimedText(text: list.map(\.text).joined(), start: 100, end: words.last!.end)
        return SpeakerNamer(cues: cues).lines(segments: [line], words: words, voices: voices)[0].map { "\($0.name ?? "相手"): \($0.line.text)" }
    }

    func testAPieceOfASentenceTakesItsNameOnlyWhenTheVoiceAllows() {
        func sentence(_ sound: [Float]?) -> [String] {
            names([("次の打ち合わせは", ["Aoki"], aoki), ("火曜日の", ["Aoki", "Baba"], sound), ("午後にします。", ["Aoki"], aoki)])
        }
        XCTAssertEqual(sentence(aoki), ["Aoki: 次の打ち合わせは火曜日の午後にします。"])
        XCTAssertEqual(sentence(nil), ["Aoki: 次の打ち合わせは火曜日の午後にします。"], "too short to tell, so the sentence decides")
        XCTAssertEqual(sentence(likeBaba), ["Aoki: 次の打ち合わせは", "相手: 火曜日の", "Aoki: 午後にします。"])
        XCTAssertEqual(sentence(baba), ["Aoki: 次の打ち合わせは", "Baba: 火曜日の", "Aoki: 午後にします。"])
    }

    func testAClearVoiceNamesOnlySomebodyTheMarksAllow() {
        XCTAssertEqual(names([("わかりました。", ["Aoki", "Baba"], baba)]), ["Baba: わかりました。"])
        XCTAssertEqual(names([("わかりました。", [], baba)]), ["Baba: わかりました。"])
        XCTAssertEqual(names([("わかりました。", ["Aoki", "Baba"], chiba)]), ["相手: わかりました。"], "the marks say it was not Chiba")
        XCTAssertEqual(names([("わかりました。", [], likeBaba)]), ["相手: わかりました。"], "not clear enough")
        XCTAssertEqual(names([("わかりました。", ["Aoki", "Baba"], [0.7071, 0.7071, 0])]), ["相手: わかりました。"], "two people fit")
    }

    func testANameGoesAwayWhereTheVoiceIsAnotherPersons() {
        XCTAssertEqual(names([("わかりました。", ["Aoki"], aoki)]), ["Aoki: わかりました。"])
        XCTAssertEqual(names([("わかりました。", ["Aoki"], baba)]), ["相手: わかりました。"], "the mark and the voice disagree, so neither wins")
        XCTAssertEqual(names([("わかりました。", ["Aoki"], [0, 0, -1])]), ["Aoki: わかりました。"], "0.8 s like nobody may be a weak end of a sentence")
    }

    func testNobodyIsKnownFromTooLittleOrInAOneOnOneCall() {
        XCTAssertEqual(names([("わかりました。", ["Aoki"], baba)], samples: 2), ["Aoki: わかりました。"])
        XCTAssertEqual(names([("わかりました。", [], baba)], samples: 2), ["相手: わかりました。"])
        XCTAssertEqual(names([("わかりました。", [], baba)], oneOnOne: true), ["Aoki: わかりました。"])
    }
}
