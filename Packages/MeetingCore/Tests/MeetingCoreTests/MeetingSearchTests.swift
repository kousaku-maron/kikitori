import XCTest
@testable import MeetingCore

final class MeetingSearchTests: XCTestCase {
    private var root = URL(fileURLWithPath: "/")
    private let start = Date(timeIntervalSince1970: 1_790_000_000)

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-search-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func segment(_ speaker: Speaker, _ start: Double, _ text: String, name: String? = nil,
                         dropped: TranscriptSegment.DropReason? = nil) -> TranscriptSegment {
        TranscriptSegment(speaker: speaker, start: start, end: start + 2, text: text, dropped: dropped, name: name)
    }

    /// `day` puts the meetings in order.
    @discardableResult
    private func write(_ id: String, day: Int = 0, title: String? = nil, inCall: [String] = [], _ segments: [TranscriptSegment]) throws -> URL {
        let folder = root.appendingPathComponent(id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let record = MeetingRecord(id: id, state: .done, startedAt: start.addingTimeInterval(Double(day) * 86_400), sampleRate: 48_000,
                                   devices: .init(mic: "Mic", system: "System"))
        try MeetingStore.write(record, to: folder)
        try MeetingStore.setTitle(title, in: folder)
        if !inCall.isEmpty { try MeetingStore.writeParticipants(inCall, to: folder) }
        try MeetingStore.write(Transcript(meetingId: id, pass: .final, model: "test", language: "ja", segments: segments), record: record, to: folder)
        return folder
    }

    /// The meetings and lines found, as 「id: 発言 | 発言」.
    private func found(_ text: String, in index: MeetingIndex) async -> [String] {
        await index.results(for: SearchQuery(text)).map { result in
            ([result.meeting.id + ":"] + [result.hits.map { result.meeting.lines[$0].text }.joined(separator: " | ")]).joined(separator: " ")
        }
    }

    private func index() async -> MeetingIndex { await MeetingIndex(root: root).refreshed() }

    func testWidthCaseAndKanaDoNotMatter() {
        for (typed, text) in [("ｶﾞｲﾄﾞ", "新しいガイドです"), ("がいど", "新しいガイドです"), ("ガイド", "あたらしいがいどです"), ("ＡＰＩ", "その api を"),
                              ("api", "その ＡＰＩ を"), ("１２", "全部で12件"), ("ヴ", "ゔ"), ("が", "か\u{3099}"), ("データー", "ﾃﾞｰﾀｰ")] {
            XCTAssertEqual(SearchQuery(typed).pieces(of: text).filter(\.isMatch).count, 1, "\(typed) in \(text)")
        }
        for (typed, text) in [("かいど", "ガイド"), ("予算", "予 定と計算")] {
            XCTAssertEqual(SearchQuery(typed).pieces(of: text).filter(\.isMatch), [], "\(typed) in \(text)")
        }
        XCTAssertTrue(SearchQuery(" 　\n").isEmpty)
        XCTAssertEqual(SearchQuery("よさん　ヨサン"), SearchQuery(" よさん"))
    }

    func testAPieceIsWhatWasWrittenNotWhatWasTyped() {
        XCTAssertEqual(SearchQuery("ｶﾞｲﾄﾞ api").pieces(of: "ＡＰＩのガイド。").map { ($0.isMatch ? "*" : "") + $0.text }, ["*ＡＰＩ", "の", "*ガイド", "。"])
        // Words that overlap or touch are one piece.
        XCTAssertEqual(SearchQuery("予算案 算案の").pieces(of: "予算案の件").map(\.text), ["予算案の", "件"])
        XCTAssertEqual(SearchQuery("がいど").pieces(of: "新ｶﾞｲﾄﾞ版").map(\.text), ["新", "ｶﾞｲﾄﾞ", "版"])
        let long = String(repeating: "あ", count: 50) + "予算" + String(repeating: "い", count: 200)
        let pieces = SearchQuery("予算").pieces(of: long, lead: 8)
        XCTAssertEqual(pieces.map(\.text).prefix(3), ["…", String(repeating: "あ", count: 8), "予算"])
        XCTAssertEqual(pieces.last?.text, "…")
        XCTAssertEqual(SearchQuery("予算").pieces(of: "予算の件", lead: 8).map(\.text), ["予算", "の件"])
    }

    func testFindsTitlesNamesAndWhatWasSaidTheNewestFirst() async throws {
        try write("a", day: 0, title: "予算の相談", [segment(.me, 0, "始めます。")])
        try write("b", day: 2, [segment(.me, 0, "来週の予算です。"), segment(.other, 9, "はい、わかりました。", name: "青木")])
        try write("c", day: 1, inCall: ["緑川"], [segment(.me, 0, "別の話です。")])
        let index = await index()
        var found = await found("予算", in: index)
        XCTAssertEqual(found, ["b: 来週の予算です。", "a: "])
        found = await self.found("みどりかわ", in: index)
        XCTAssertEqual(found, [], "a name is found as it is written")
        found = await self.found("緑川", in: index)
        XCTAssertEqual(found, ["c: "])
        found = await self.found("青木", in: index)
        XCTAssertEqual(found, ["b: "])
        found = await self.found("", in: index)
        XCTAssertEqual(found, [])
    }

    func testAMeetingMustHaveAllTheWords() async throws {
        try write("both", day: 2, [segment(.me, 0, "予算と採用です。"), segment(.other, 9, "予算だけです。"), segment(.me, 19, "採用だけです。")])
        try write("apart", day: 1, [segment(.me, 0, "予算だけです。"), segment(.other, 9, "採用だけです。")])
        try write("title", day: 0, title: "採用", [segment(.me, 0, "予算だけです。")])
        try write("one", day: 3, [segment(.me, 0, "予算だけです。")])
        let found = await found("予算　採用", in: index())
        XCTAssertEqual(found, ["both: 予算と採用です。", "apart: 予算だけです。 | 採用だけです。", "title: 予算だけです。"])
    }

    func testHiddenLinesAreNotFoundAndACutWordIs() async throws {
        try write("a", [segment(.me, 0, "来週のプロ"), segment(.me, 2, "ジェクトの件です。"),
                        segment(.other, 10, "ひみつの回り込み", dropped: .echo),
                        segment(.other, 20, "資料のほうは", name: "青木"), segment(.me, 21, "なるほど"), segment(.other, 23.6, "明日送ります", name: "青木")])
        let index = await index()
        var found = await found("プロジェクト", in: index)
        XCTAssertEqual(found, ["a: 来週のプロジェクトの件です。"])
        found = await self.found("回り込み", in: index)
        XCTAssertEqual(found, [])
        // A reply below a bubble is a line of its own, and never a part of the words around it.
        found = await self.found("資料のほうは明日", in: index)
        XCTAssertEqual(found.count, 1)
        let result = await index.results(for: SearchQuery("なるほど"))
        let line = try XCTUnwrap(result.first.map { $0.meeting.lines[$0.hits[0]] })
        XCTAssertEqual([line.speaker, line.text], ["自分", "なるほど"])
        let transcript = try XCTUnwrap(MeetingStore.readTranscript(in: root.appendingPathComponent("a")))
        let bubbles = JoinedSegments.join(transcript.visibleSegments, cues: [], overReplies: true)
        XCTAssertEqual(bubbles.filter { $0.holds(line.place) }.map(\.first.text), ["資料のほうは"])
    }

    func testFollowsEveryChangeOnTheDisk() async throws {
        let folder = try write("a", title: "予算", [segment(.other, 0, "古い言葉です。", name: "青木")])
        try write("b", day: 1, [segment(.me, 0, "古い言葉です。")])
        var index = await index()
        var found = await found("古い", in: index)
        XCTAssertEqual(found.count, 2)

        try MeetingStore.setTitle("採用", in: folder)
        try MeetingStore.renameSpeaker("青木", to: "緑川", in: folder)
        index = await index.refreshed()
        for (word, count) in [("予算", 0), ("採用", 1), ("青木", 0), ("緑川", 1)] {
            found = await self.found(word, in: index)
            XCTAssertEqual(found.count, count, word)
        }

        // 清書し直す, or another Mac.
        try write("a", title: "採用", [segment(.me, 0, "新しい言葉です。")])
        try MeetingStore.delete(root.appendingPathComponent("b"))
        index = await index.refreshed()
        found = await self.found("古い", in: index)
        XCTAssertEqual(found, [])
        found = await self.found("新しい", in: index)
        XCTAssertEqual(found, ["a: 新しい言葉です。"])
    }

    /// Prints how long it takes. `KIKITORI_SEARCH_MEETINGS=300 swift test -Xswiftc -O --filter MeetingSearchTests/testSpeed`
    func testSpeed() async throws {
        guard let count = ProcessInfo.processInfo.environment["KIKITORI_SEARCH_MEETINGS"].flatMap(Int.init) else {
            throw XCTSkip("set KIKITORI_SEARCH_MEETINGS to the number of made-up meetings")
        }
        // An hour of talk: 700 lines of about 30 letters, half of them kana.
        let words = ["来週の", "リリース", "について", "確認", "しました", "ので", "資料を", "共有", "します", "それから", "API の", "設計は", "もう少し", "考えて", "みます"]
        for meeting in 0..<count {
            let lines: [TranscriptSegment] = (0..<700).map { line in
                let text = (0..<8).map { word -> String in words[(meeting + line * 7 + word * word * 5) % words.count] }.joined()
                return segment(line / 3 % 2 == 0 ? .me : .other, Double(line) * 5, text + "。")
            }
            try write("m\(meeting)", day: meeting, title: "定例 \(meeting)", lines)
        }
        let clock = ContinuousClock()
        var index = MeetingIndex(root: root)
        var times = [("read all", await clock.measure { index = await index.refreshed() })]
        try MeetingStore.setTitle("予算", in: root.appendingPathComponent("m0"))
        times.append(("read one again", await clock.measure { index = await index.refreshed() }))
        for word in ["予算", "リリース", "の", "ぴったりない言葉", "api 確認"] {
            var results: [SearchResult] = []
            times.append((word, await clock.measure { results = await index.results(for: SearchQuery(word)) }))
            print(word, results.count, "meetings,", results.reduce(0) { $0 + $1.hits.count }, "lines")
        }
        for (what, time) in times { print(what, time) }
    }
}
