import XCTest
@testable import MeetingCore

final class VoiceClipTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-clip-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func touch(_ names: String...) throws {
        for name in names { try Data().write(to: folder.appendingPathComponent(name)) }
    }

    private func bubble(_ speaker: Speaker, _ lines: [(start: Double, end: Double, letters: Int)]) throws -> JoinedSegments {
        let joined = JoinedSegments.join(lines.map {
            TranscriptSegment(speaker: speaker, start: $0.start, end: $0.end, text: String(repeating: "あ", count: $0.letters))
        }, cues: [])
        XCTAssertEqual(joined.count, 1)
        return try XCTUnwrap(joined.first)
    }

    func testEachSideIsHeardOnItsOwnTrack() throws {
        let (mine, theirs) = (try bubble(.me, [(10, 12, 5)]), try bubble(.other, [(10, 12, 5)]))
        XCTAssertNil(VoiceClip(of: mine, in: folder))
        try touch("mic.caf")
        XCTAssertEqual(VoiceClip(of: mine, in: folder)?.file.lastPathComponent, "mic.caf")
        XCTAssertNil(VoiceClip(of: theirs, in: folder), "never the other side's track")
        try touch("mic.aec.caf", "system.caf")
        XCTAssertEqual(VoiceClip(of: mine, in: folder)?.file.lastPathComponent, "mic.aec.caf", "without the echo")
        XCTAssertEqual(VoiceClip(of: theirs, in: folder)?.file.lastPathComponent, "system.caf")
    }

    func testAClipStartsALittleBeforeItsLineAndEndsWithTheBubble() throws {
        try touch("system.caf")
        let joined = try bubble(.other, [(10, 12, 5), (13, 16, 5), (17, 20, 5)])
        func times(from line: Int) throws -> [Double] {
            let clip = try XCTUnwrap(VoiceClip(of: joined, from: line, in: folder))
            return [clip.start, clip.end]
        }
        XCTAssertEqual(try times(from: 0), [9.5, 20.3])
        XCTAssertEqual(try times(from: 1), [12.5, 20.3])
        XCTAssertEqual(try times(from: 9), [16.5, 20.3], "a line that is gone counts as the last")
        XCTAssertEqual(VoiceClip(of: try bubble(.other, [(0.2, 2, 5)]), in: folder)?.start, 0)
    }

    func testTheFramesStayInsideTheFile() throws {
        try touch("system.caf")
        let clip = try XCTUnwrap(VoiceClip(of: try bubble(.other, [(10, 12, 5)]), in: folder))
        XCTAssertEqual(clip.frames(rate: 16_000, length: 1_000_000), 152_000..<196_800)
        XCTAssertEqual(clip.frames(rate: 48_000, length: 500_000), 456_000..<500_000)
        XCTAssertNil(clip.frames(rate: 48_000, length: 456_000), "the recording was cut off before it")
    }

    func testARowGivesTheLineItBeginsWith() throws {
        // Three lines of 20, 30, and 10 letters in six rows of 10.
        let rows = BubbleRows(try bubble(.me, [(0, 2, 20), (2, 5, 30), (5, 6, 10)]), rows: 6)
        XCTAssertEqual((0..<6).map(rows.line), [0, 0, 1, 1, 1, 2])
        XCTAssertEqual((0..<3).map(rows.row), [0, 2, 5])
        // The second starts in the middle of the second row, which begins with the first.
        let uneven = BubbleRows(try bubble(.me, [(0, 2, 15), (2, 5, 25)]), rows: 4)
        XCTAssertEqual((0..<4).map(uneven.line), [0, 0, 1, 1])
        XCTAssertEqual((0..<2).map(uneven.row), [0, 2])
        let one = BubbleRows(try bubble(.me, [(0, 2, 5), (2, 5, 5)]), rows: 1)
        XCTAssertEqual(one.line(atRow: 0), 0)
    }
}
