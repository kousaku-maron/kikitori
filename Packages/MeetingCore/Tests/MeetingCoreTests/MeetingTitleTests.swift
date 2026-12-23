import XCTest
@testable import MeetingCore

final class MeetingTitleTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-title-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try MeetingStore.write(record(state: .recording), to: folder)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func record(state: MeetingRecord.State) -> MeetingRecord {
        MeetingRecord(id: "20261218-101500", state: state, startedAt: Date(timeIntervalSince1970: 1_797_563_700),
                      endedAt: nil, sampleRate: 48_000, devices: .init(mic: "m", system: "s"))
    }

    func testRenamingWhileRecordingKeepsEveryOtherField() throws {
        try MeetingStore.setTitle("週次定例", in: folder)
        let saved = try MeetingStore.readRecord(in: folder)
        XCTAssertEqual(saved.title, "週次定例")
        XCTAssertEqual(saved.state, .recording)
        XCTAssertEqual(saved.sampleRate, 48_000)
        XCTAssertEqual(saved.devices.mic, "m")
    }

    func testStateWritesAfterARenameKeepTheTitle() throws {
        try MeetingStore.setTitle("週次定例", in: folder)
        var done = record(state: .done)
        done.endedAt = Date()
        try MeetingStore.write(done, to: folder)
        let saved = try MeetingStore.readRecord(in: folder)
        XCTAssertEqual(saved.state, .done)
        XCTAssertEqual(saved.title, "週次定例", "the recorder's copy of the record has no title and must not erase it")
    }

    func testABlankTitleFallsBackToTheStartTimeAndLeavesNoKey() throws {
        try MeetingStore.setTitle("週次定例", in: folder)
        try MeetingStore.setTitle("  \n", in: folder)
        let saved = try MeetingStore.readRecord(in: folder)
        XCTAssertNil(saved.title)
        XCTAssertEqual(saved.displayTitle, meetingTitle(saved.startedAt))
        let json = try String(contentsOf: folder.appendingPathComponent(MeetingStore.recordFileName), encoding: .utf8)
        XCTAssertFalse(json.contains("\"title\""))
    }

    func testTitlesAreTrimmedAndTheWriteLeavesNoTemporaryFiles() throws {
        try MeetingStore.setTitle("  採用面談  ", in: folder)
        XCTAssertEqual(try MeetingStore.readRecord(in: folder).title, "採用面談")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [MeetingStore.recordFileName])
    }

    func testAMeetingJSONWithoutATitleStillReads() throws {
        let old = """
        {"version":1,"id":"x","state":"done","startedAt":"2026-12-18T01:15:00Z","sampleRate":48000,
         "devices":{"mic":"m","system":"s"}}
        """
        try Data(old.utf8).write(to: folder.appendingPathComponent(MeetingStore.recordFileName))
        XCTAssertNil(try MeetingStore.readRecord(in: folder).title)
    }
}
