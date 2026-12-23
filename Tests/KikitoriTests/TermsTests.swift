import HaasCoreML
import SpeakerCues
import XCTest
@testable import Kikitori

final class TermsTests: XCTestCase {
    private var directory: URL!

    override func setUp() { directory = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-terms-\(UUID().uuidString)") }
    override func tearDown() { try? FileManager.default.removeItem(at: directory) }

    func testATermIsCleanedAndNeedsAWrittenForm() throws {
        let term = try XCTUnwrap(Term(written: " 霧浜\n計画 ", readings: "きりはまけいかく、 ,キリハマ，きりはまけいかく"))
        XCTAssertEqual(term.written, "霧浜 計画")
        XCTAssertEqual(term.readings, ["きりはまけいかく", "キリハマ"])
        XCTAssertEqual(term.readingsText, "きりはまけいかく、キリハマ")
        XCTAssertEqual(try XCTUnwrap(Term(written: "Haas", readings: "")).readings, [])
        XCTAssertNil(Term(written: " \n", readings: "はーす"))
        XCTAssertNil(Term(written: "\u{1C}"), "the model would refuse the whole list for it")
    }

    func testEachWordIsThereOnceAndTheNewestIsFirst() throws {
        var list = TermList()
        for (written, readings) in [("Haas", "はーす"), ("Norvexa", ""), ("Haas", "ハース")] { list.add(try XCTUnwrap(Term(written: written, readings: readings))) }
        XCTAssertEqual(list.terms.map(\.written), ["Haas", "Norvexa"])
        XCTAssertEqual(list.terms[0].readings, ["はーす", "ハース"])

        let id = list.terms[1].id
        list.replace(id, with: try XCTUnwrap(Term(written: "Lumitra", readings: "るみとら")))
        XCTAssertEqual(list.terms.map(\.written), ["Haas", "Lumitra"])
        XCTAssertEqual(list.terms[1].id, id)
        list.replace(id, with: try XCTUnwrap(Term(written: "Haas")))
        XCTAssertEqual(list.terms.map(\.id), [id], "two of the same become one")
        list.remove(id)
        XCTAssertEqual(list.terms, [])
    }

    func testATermIsFoundByHowItIsWrittenOrSaidInEitherKana() throws {
        var list = TermList()
        for (written, readings) in [("青葉台", "あおばだい"), ("Lumitra", "ルミトラ"), ("K-Loom", "")] { list.add(try XCTUnwrap(Term(written: written, readings: readings))) }
        func found(_ query: String) -> [String] { list.terms(matching: query).map(\.written) }
        XCTAssertEqual(found("青葉"), ["青葉台"])
        XCTAssertEqual(found("アオバ"), ["青葉台"])
        XCTAssertEqual(found("るみ"), ["Lumitra"])
        XCTAssertEqual(found("k-loom"), ["K-Loom"])
        XCTAssertEqual(found("みどり"), [])
        XCTAssertEqual(found(" "), ["K-Loom", "Lumitra", "青葉台"], "nothing asked, nothing hidden")
    }

    func testTheListIsKeptAndABrokenFileIsMovedAside() throws {
        let store = TermStore(directory: directory)
        XCTAssertEqual(store.load(), TermList())
        var list = TermList()
        for written in ["Haas", "霧浜計画"] { list.add(try XCTUnwrap(Term(written: written, readings: "はーす"))) }
        try store.save(list)
        XCTAssertEqual(store.load().terms.map(\.written), ["霧浜計画", "Haas"])

        for broken in ["{", #"{"version":2,"terms":[]}"#] {
            try Data(broken.utf8).write(to: directory.appendingPathComponent(TermStore.fileName))
            XCTAssertEqual(store.load(), TermList())
            XCTAssertEqual(try String(contentsOf: directory.appendingPathComponent(TermStore.brokenFileName), encoding: .utf8), broken)
        }
    }

    func testTheTermsAreApartFromTheMeetingsAndFromTheOtherEdition() {
        XCTAssertEqual(TermStore().directory, AppEdition.development.dataDirectory)
        XCTAssertNotEqual(AppEdition.development.dataDirectory, AppEdition.release.dataDirectory)
        XCTAssertNotEqual(TermStore().directory, MeetingStore.meetingsRoot)
    }

    /// 「ただ」 is a reading and also the start of 「ただし」.
    func testAReadingInHiraganaDoesNotTouchEverydayWords() throws {
        let terms = [("TADA", "ただ"), ("Haas", "はーす"), ("kikitori", "聞き取り")].compactMap { Term(written: $0.0, readings: $0.1) }
        let vocabulary = try XCTUnwrap(Vocabulary(terms))
        XCTAssertEqual(vocabulary.format("ただし、ハースとタダと聞き取りの話です。"), "ただし、HaasとTADAとkikitoriの話です。")
        XCTAssertNil(Vocabulary([Term]()))
    }

    /// The model writes a term as one word, which may hold a space or end in 「!」.
    func testATermIsNamedAsAWholeAndPunctuationStaysWithIt() {
        let result = HaasLines.text([
            TimedPiece(text: "次は", start: 0, end: 0.4), TimedPiece(text: "Third Intelligence", start: 0.4, end: 1.6), TimedPiece(text: "。", start: 1.6, end: 1.6),
            TimedPiece(text: "はい", start: 1.7, end: 2), TimedPiece(text: "。", start: 2, end: 2),
        ])
        XCTAssertEqual(result.lines.map(\.text), ["次はThird Intelligence。", "はい。"])
        let cues = [SpeakerCue(start: 0, end: 1.65, who: .person("A"), source: .ax), SpeakerCue(start: 1.65, end: 3, who: .person("B"), source: .ax)]
        let lines = SegmentFilter.place(result, offset: 0, namer: SpeakerNamer(cues: cues))
        XCTAssertEqual(lines.map(\.text), ["次はThird Intelligence。", "はい。"])
        XCTAssertEqual(lines.map(\.name), ["A", "B"])
    }
}

/// What the model on this Mac makes of made-up names. CI does not have the model; README.md says how
/// to pass it. The voice goes to a file, so nothing is heard.
final class HaasTermsTests: XCTestCase {
    private static let terms = [("Norvexa", "のるべくさ"), ("Lumitra", "るみとら"), ("Quorela", "くおれら")].compactMap { Term(written: $0.0, readings: $0.1) }
    private static let spoken = "来週は、ノルベクサとルミトラの打ち合わせです。クオレラの資料は、明日送ります。"
    /// None of the terms, but words that sound a little like them.
    private static let other = "ルーマニアの虎の話です。乗るべきバスは、霧が晴れてから来ます。"

    func testBothPassesWriteTheTermsAndKeepTheTimes() async throws {
        let speech = try HaasWritingTests.speech(Self.spoken)
        let plain = try await read(speech, terms: []), listed = try await read(speech, terms: Self.terms)
        for text in [listed.final, listed.live] { for term in Self.terms { XCTAssertTrue(text.contains(term.written), "\(term.written): \(text)") } }
        for text in [plain.final, plain.live] { for term in Self.terms { XCTAssertFalse(text.contains(term.written), text) } }
        for words in [listed.finalWords, listed.liveWords] {
            XCTAssertFalse(words.isEmpty)
            for (word, next) in zip(words, words.dropFirst()) { XCTAssertLessThanOrEqual(word.end, next.start + 1e-9, "\(word) \(next)") }
        }
        // What is not a term is where it is without them.
        let kept = plain.finalWords.filter { word in listed.finalWords.contains(word) }
        XCTAssertGreaterThan(Double(kept.count), Double(plain.finalWords.count) * 0.5)
    }

    func testOtherWordsAndSilenceStayAsTheyAre() async throws {
        let speech = try HaasWritingTests.speech(Self.other)
        let plain = try await read(speech, terms: []), listed = try await read(speech, terms: Self.terms)
        XCTAssertEqual(plain, listed)
        let silence = try await read([Float](repeating: 0, count: 80_000), terms: Self.terms)
        XCTAssertEqual(silence, Reading())
    }

    private struct Reading: Equatable {
        var final = "", live = ""
        var finalWords: [TimedText] = [], liveWords: [TimedText] = []
    }

    private func read(_ samples: [Float], terms: [Term]) async throws -> Reading {
        let transcriber = HaasTranscriber(engine: try Self.engine.get(), terms: terms), block = 1600
        let result = try await transcriber.transcribe(AudioChunk(speaker: .other, startFrame: 0, samples: samples))
        let live = try await transcriber.startLive()
        var ended = "", words: [Double: [TimedText]] = [:]
        for start in stride(from: 0, to: samples.count, by: block) {
            let update = try await live.advance(LiveAudio(me: [], other: Array(samples[start..<min(start + block, samples.count)]), otherStart: start))
            ended += update.ended.map(\.text).joined()
            words.merge(update.words) { $1 }
        }
        return Reading(final: result.lines.map(\.text).joined(), live: ended, finalWords: result.words,
                       liveWords: words.sorted { $0.key < $1.key }.flatMap(\.value))
    }

    private static let engine = Result { () throws -> HaasEngine in
        guard let model = ProcessInfo.processInfo.environment["KIKITORI_HAAS_MODEL"] else { throw XCTSkip("no KIKITORI_HAAS_MODEL") }
        return HaasEngine(directory: URL(fileURLWithPath: model))
    }
}
