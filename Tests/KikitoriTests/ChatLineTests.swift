import SpeakerCues
import XCTest
@testable import Kikitori
@testable import MeetingCore

final class ChatLineTests: XCTestCase {
    private func segment(_ speaker: Speaker, _ start: Double, name: String? = nil) -> TranscriptSegment {
        TranscriptSegment(speaker: speaker, start: start, end: start + 2, text: "x", name: name)
    }

    func testEachPersonStartsABubbleWithTheirName() {
        let lines = ChatLine.lines([
            segment(.other, 0, name: "Aoki"), segment(.other, 3, name: "Aoki"), segment(.other, 6, name: "Baba"),
            segment(.other, 9), segment(.me, 12),
        ])
        XCTAssertEqual(lines.map(\.text), ["x x", "x", "x", "x"])
        XCTAssertEqual(lines.map(\.showsName), [true, true, true, false], "an unnamed line among names says 相手")
        XCTAssertEqual(lines[0].spokenLabel, "Aoki、00:00、x x")
    }

    func testOnlyAPauseShowsTheTimeAgain() {
        let long = String(repeating: "あ", count: 199) + "。"
        let lines = ChatLine.lines([(0, long), (2, "続き。"), (20, "次の話。")].map { TranscriptSegment(speaker: .other, start: $0.0, end: $0.0 + 2, text: $0.1) })
        XCTAssertEqual(lines.map(\.text), [long, "続き。", "次の話。"])
        XCTAssertEqual(lines.map(\.startsRun), [true, false, true])
    }

    func testLinesFollowTheRecordingOrderWhateverTheInputOrder() {
        let lines = ChatLine.lines([segment(.me, 9), segment(.other, 0), segment(.me, 6)])
        XCTAssertEqual(lines.map(\.start), [0, 6])
        XCTAssertEqual(lines[1].joined.segments.map(\.start), [6, 9])
    }

    func testTheMarkdownHasTheBubblesOfTheScreenAndTheJsonKeepsItsLines() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-joined-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func line(_ speaker: Speaker, _ start: Double, _ text: String, dropped: TranscriptSegment.DropReason? = nil, name: String? = nil) -> TranscriptSegment {
            TranscriptSegment(speaker: speaker, start: start, end: start + 2, text: text, dropped: dropped, name: name)
        }
        let transcript = Transcript(meetingId: "m", pass: .final, model: "test", language: "ja", segments: [
            line(.me, 0, "始めます。"), line(.other, 2, "えー", dropped: .filler), line(.me, 3, "次は印刷です。"),
            line(.other, 6, "はい。"), line(.other, 9, "お願いします。"), line(.other, 12, "木曜日です。", name: "Aoki"),
        ])
        try MeetingStore.writeSpeakerCues([SpeakerCue(start: 6, end: 8, who: .voice("1"), source: .voice),
                                           SpeakerCue(start: 9, end: 11, who: .voice("2"), source: .voice)], to: folder)
        let record = MeetingRecord(id: "m", state: .done, startedAt: Date(timeIntervalSince1970: 0), endedAt: nil, sampleRate: 48_000,
                                   devices: .init(mic: "mic", system: "system"))
        try MeetingStore.write(transcript, record: record, to: folder)
        let markdown = try String(contentsOf: folder.appendingPathComponent(MeetingStore.transcriptMarkdownFileName), encoding: .utf8)
        let body = markdown.components(separatedBy: "\n\n").dropFirst(2).joined(separator: "\n\n").trimmingCharacters(in: .newlines)
        XCTAssertEqual(body, """
            **自分** [00:00:00]
            始めます。次は印刷です。

            **相手** [00:00:06]
            はい。

            **相手** [00:00:09]
            お願いします。

            **Aoki** [00:00:12]
            木曜日です。
            """)
        let written = try XCTUnwrap(MeetingStore.readTranscript(in: folder))
        XCTAssertEqual(written, transcript)
        XCTAssertEqual(ChatLine.lines(written.visibleSegments, cues: MeetingStore.readSpeakerCues(in: folder)).map(\.text),
                       ["始めます。次は印刷です。", "はい。", "お願いします。", "木曜日です。"])
    }

    func testMyLinesGoOnTheRightAndNamesStayHiddenWithOneOtherSpeaker() {
        let lines = ChatLine.lines([segment(.other, 0), segment(.me, 3)])
        XCTAssertEqual(lines.map(\.isMine), [false, true])
        XCTAssertEqual(lines.map(\.showsName), [false, false])
    }

    func testClockDropsTheHourUntilThereIsOne() {
        XCTAssertEqual(clock(12), "00:12")
        XCTAssertEqual(clock(756), "12:36")
        XCTAssertEqual(clock(3723), "1:02:03")
    }

    func testVoiceOverReadsWhoWhenAndWhat() {
        let segments = [TranscriptSegment(speaker: .me, start: 19.5, end: 20, text: "お願いします。"),
                        TranscriptSegment(speaker: .other, start: 3723, end: 3724, text: "はい。")]
        XCTAssertEqual(ChatLine.lines(segments).map(\.spokenLabel), ["自分、00:19、お願いします。", "相手、1:02:03、はい。"])
    }

    func testAShortReplyStandsBelowTheBubbleAndOnlyThere() throws {
        func line(_ speaker: Speaker, _ start: Double, _ text: String, name: String? = nil) -> TranscriptSegment {
            TranscriptSegment(speaker: speaker, start: start, end: start + 1, text: text, name: name)
        }
        let segments = [line(.me, 0, "受付は二人です。"), line(.other, 1, "うん。", name: "Aoki"), line(.me, 2, "机も運びます。"),
                        line(.other, 5, "ありがとうございます。", name: "Aoki"), line(.me, 6, "はい。"), line(.other, 7, "助かります。", name: "Aoki")]
        let lines = ChatLine.lines(segments)
        XCTAssertEqual(lines.map(\.text), ["受付は二人です。机も運びます。", "ありがとうございます。助かります。"])
        XCTAssertEqual(lines.map(\.replies), [["Aoki　うん。"], ["自分　はい。"]])
        XCTAssertEqual(lines.map(\.spokenLabel), ["自分、00:00、受付は二人です。机も運びます。\n相づち、Aoki、うん。",
                                                 "Aoki、00:05、ありがとうございます。助かります。\n相づち、自分、はい。"])
        XCTAssertEqual(lines[0].joined.segments.map(\.start), [0, 2])
        XCTAssertEqual(lines[0].id, ChatLine.lines(Array(segments.prefix(2)))[0].id, "the bubble stays where it is")

        let transcript = Transcript(meetingId: "m", pass: .final, model: "test", language: "ja", segments: segments)
        let record = MeetingRecord(id: "m", state: .done, startedAt: Date(timeIntervalSince1970: 0), endedAt: nil, sampleRate: 48_000,
                                   devices: .init(mic: "mic", system: "system"))
        let markdown = TranscriptMarkdown.render(transcript, record: record)
        XCTAssertTrue(markdown.contains("**Aoki** [00:00:01]\nうん。"), "an export keeps every line in its place")
    }

    func testKeysMoveThroughTheLinesAndStopAtTheEnds() {
        let lines = ChatLine.lines((0..<30).map { TranscriptSegment(speaker: $0 % 2 == 0 ? .me : .other, start: Double($0), end: Double($0), text: "") })
        XCTAssertEqual(ChatLine.move(.downArrow, from: nil, in: lines), lines[0].id)
        XCTAssertEqual(ChatLine.move(.pageDown, from: lines[0].id, in: lines), lines[10].id)
        XCTAssertEqual(ChatLine.move(.end, from: lines[10].id, in: lines), lines[29].id)
        XCTAssertEqual(ChatLine.move(.downArrow, from: lines[29].id, in: lines), lines[29].id)
        XCTAssertEqual(ChatLine.move(.home, from: lines[29].id, in: lines), lines[0].id)
        XCTAssertNil(ChatLine.move(.downArrow, from: nil, in: []))
    }
}
