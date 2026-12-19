import XCTest
@testable import Kikitori

@MainActor
final class ParticipantsTests: XCTestCase {
    private func transcript(_ lines: [(Speaker, String?)]) -> Transcript {
        Transcript(meetingId: "m", pass: .final, model: "sample", language: "ja", segments: lines.enumerated().map { index, line in
            TranscriptSegment(speaker: line.0, start: Double(index), end: Double(index) + 1, text: "ひみつの話", name: line.1)
        })
    }

    func testKnownNamesAreListedOnceInTheOrderTheySpeak() {
        XCTAssertEqual(transcript([(.other, "名前B"), (.me, nil), (.other, "名前A"), (.other, nil), (.other, "名前B")]).participants, "名前B、名前A")
        XCTAssertEqual(transcript(["A", "B", "C", "D", "E"].map { (.other, $0) }).participants, "A、B、C ほか 2 人")
    }

    func testWithoutNamesItSaysWhichSidesSpoke() {
        XCTAssertEqual(transcript([(.other, nil), (.me, nil)]).participants, "自分と相手")
        XCTAssertEqual(transcript([(.me, nil)]).participants, "自分")
        XCTAssertNil(transcript([]).participants)
    }

    func testTheListFollowsARenamedSpeaker() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-people-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let (library, ids) = try DesignSnapshots.sampleLibrary(in: root)
        for _ in 0..<100 where library.participants[ids[0]] == nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(library.participants[ids[0]], "佐藤 花子、Tanaka Ken")
        let item = try XCTUnwrap(library.items.first { $0.id == ids[0] })
        _ = library.renameSpeaker("Tanaka Ken", to: "田中 健", in: item)
        XCTAssertEqual(library.participants[ids[0]], "佐藤 花子、田中 健")
    }
}
