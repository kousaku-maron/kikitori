import AVFoundation
import XCTest
@testable import Kikitori
@testable import MeetingCore

final class ExportTests: XCTestCase {
    private var root: URL!
    private var meeting: URL!
    private var downloads: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-export-test-\(UUID().uuidString)")
        meeting = root.appendingPathComponent("20261218-101500")
        downloads = root.appendingPathComponent("Downloads")
        for dir in [meeting!, downloads!] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func writeTranscript() throws {
        let record = MeetingRecord(id: "20261218-101500", state: .done, startedAt: Date(), endedAt: Date(),
                                   sampleRate: 48_000, devices: .init(mic: "m", system: "s"))
        let transcript = Transcript(meetingId: record.id, pass: .final, model: "sample", language: "ja",
                                    segments: [TranscriptSegment(speaker: .me, start: 0, end: 1, text: "こんにちは")])
        try MeetingStore.write(record, to: meeting)
        try MeetingStore.write(transcript, record: record, to: meeting)
    }

    /// Half a second of a quiet tone at 48 kHz.
    private func writeTone(_ name: String) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let file = try AVAudioFile(forWriting: meeting.appendingPathComponent(name), settings: format.settings)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 24_000)!
        buffer.frameLength = 24_000
        for i in 0..<24_000 { buffer.floatChannelData![0][i] = 0.1 * sin(Float(i) * 0.05) }
        try file.write(from: buffer)
    }

    func testTranscriptsAreCopiedUnderTheMeetingName() throws {
        try writeTranscript()
        let md = try MeetingExporter.export(.markdown, folder: meeting, id: "20261218-101500", into: downloads)
        let json = try MeetingExporter.export(.json, folder: meeting, id: "20261218-101500", into: downloads)
        XCTAssertEqual(md.lastPathComponent, "kikitori-20261218-101500.md")
        XCTAssertEqual(try Data(contentsOf: md), try Data(contentsOf: meeting.appendingPathComponent("transcript.md")))
        XCTAssertEqual(try Data(contentsOf: json), try Data(contentsOf: meeting.appendingPathComponent("transcript.json")))
    }

    func testTheMarkdownOfAnOlderVersionIsMadeAnew() throws {
        try writeTranscript()
        let file = meeting.appendingPathComponent(MeetingStore.transcriptMarkdownFileName)
        let now = try Data(contentsOf: file)
        try Data("old paragraphs".utf8).write(to: file)
        let exported = try MeetingExporter.export(.markdown, folder: meeting, id: "x", into: downloads)
        XCTAssertEqual(try Data(contentsOf: exported), now)
    }

    func testExportingAgainNeverReplacesAnEarlierFile() throws {
        try writeTranscript()
        let names = try (0..<3).map { _ in
            try MeetingExporter.export(.markdown, folder: meeting, id: "20261218-101500", into: downloads).lastPathComponent
        }
        XCTAssertEqual(names, ["kikitori-20261218-101500.md", "kikitori-20261218-101500 2.md", "kikitori-20261218-101500 3.md"])
    }

    func testAMeetingWithoutATranscriptSaysSoAndWritesNothing() throws {
        XCTAssertThrowsError(try MeetingExporter.export(.json, folder: meeting, id: "x", into: downloads))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: downloads.path), [])
    }

    func testAudioIsBothSidesMixedIntoOneM4A() throws {
        try writeTone(MeetingStore.micFileName)
        try writeTone(MeetingStore.systemFileName)
        let audio = try MeetingExporter.export(.audio, folder: meeting, id: "20261218-101500", into: downloads)
        XCTAssertEqual(audio.pathExtension, "m4a")
        let file = try AVAudioFile(forReading: audio)
        XCTAssertEqual(Double(file.length) / file.fileFormat.sampleRate, 0.5, accuracy: 0.1)
    }
}
