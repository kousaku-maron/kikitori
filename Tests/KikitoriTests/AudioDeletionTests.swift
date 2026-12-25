import XCTest
@testable import Kikitori
@testable import MeetingCore

@MainActor
final class AudioDeletionTests: XCTestCase {
    private var root: URL!
    private var library: MeetingLibrary!
    private var ids: [String] = []
    private let day = 86_400.0

    /// Five transcribed meetings, each with 300 KB of audio.
    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-audio-\(UUID().uuidString)")
        (library, ids) = try DesignSnapshots.sampleLibrary(in: root)
        for item in library.items {
            for name in MeetingStore.audioFileNames { try Data(count: 100_000).write(to: item.folder.appendingPathComponent(name)) }
        }
        library.refresh()
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    private func item(_ index: Int) -> MeetingLibrary.Item { library.items.first { $0.id == ids[index] }! }

    private func setTranscribed(_ index: Int, at date: Date) throws {
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: item(index).folder.appendingPathComponent(MeetingStore.transcriptFileName).path)
    }

    private func expired(_ retention: AudioRetention, now: Date = Date()) async -> Set<String> {
        Set(await library.expiredAudio(retention, now: now).map(\.id))
    }

    func testDeletingTheAudioKeepsTheMeetingAndItsTranscript() throws {
        let before = library.audioSize
        XCTAssertGreaterThanOrEqual(before, 1_500_000)
        library.deleteAudio([item(0), item(1)])
        for index in [0, 1] {
            XCTAssertNil(item(index).audioSize)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: item(index).folder.path).sorted(),
                           ["meeting.json", "transcript.json", "transcript.md"])
            XCTAssertNotNil(library.transcript(of: item(index)))
        }
        XCTAssertNotNil(item(2).audioSize)
        XCTAssertEqual(library.audioSize, before * 3 / 5)
        XCTAssertEqual(library.folders.folder(of: ids[0])?.name, "週次定例")
    }

    func testTheAudioOfAMeetingBeingTranscribedStays() throws {
        var record = item(0).record
        record.state = .transcribing
        try MeetingStore.write(record, to: item(0).folder)
        library.refresh()
        library.deleteAudio([item(0), item(1)])
        XCTAssertNotNil(item(0).audioSize)
        XCTAssertNotNil(item(1).audioSize)
    }

    /// When 「この会議を清書し直す」 is offered.
    func testAMeetingIsTranscribedAgainOnlyWithItsAudioAndAModelAndWhenItIsDone() throws {
        func reopened(_ transcriber: Result<Transcriber, TranscriptionError>) -> MeetingLibrary {
            let reopened = MeetingLibrary(root: root.appendingPathComponent("meetings"), folderStore: MeetingFolderStore(directory: root), makeTranscriber: { transcriber })
            reopened.refresh()
            return reopened
        }
        library.deleteAudio([item(1)])
        var record = item(2).record
        record.state = .transcribing
        try MeetingStore.write(record, to: item(2).folder)
        let ready = reopened(.success(FakeTranscriber()))
        XCTAssertEqual(ids.prefix(3).map { id in ready.items.first { $0.id == id }.map(ready.canRetranscribe) }, [true, false, false])
        let withoutModel = reopened(.failure(.missingModel))
        XCTAssertEqual(withoutModel.items.count, ids.count)
        XCTAssertFalse(withoutModel.items.contains(where: withoutModel.canRetranscribe))
    }

    func testTheDaysCountFromTheEndOfTheFinalPass() async throws {
        let now = Date()
        for (index, days) in [0.0, 6.9, 7.1, 29.9, 30.1].enumerated() { try setTranscribed(index, at: now.addingTimeInterval(-days * day)) }
        var found = await expired(.forever, now: now)
        XCTAssertEqual(found, [])
        found = await expired(.untilTranscribed, now: now)
        XCTAssertEqual(found, Set(ids))
        found = await expired(.week, now: now)
        XCTAssertEqual(found, Set(ids[2...]))
        found = await expired(.month, now: now)
        XCTAssertEqual(found, [ids[4]])
    }

    func testAudioThatIsTheOnlyRecordOfSomethingIsNeverDeletedByItself() async throws {
        func write(_ index: Int, pass: Transcript.Pass, segments: [TranscriptSegment], missing: [TranscriptGap] = []) throws {
            let transcript = Transcript(meetingId: ids[index], pass: pass, model: "sample", language: "ja", segments: segments, missing: missing)
            try MeetingStore.write(transcript, record: item(index).record, to: item(index).folder)
        }
        let line = TranscriptSegment(speaker: .me, start: 0, end: 1, text: "こんにちは")
        try write(0, pass: .live, segments: [line])  // the final pass failed
        try write(1, pass: .final, segments: [line], missing: [TranscriptGap(speaker: .me, start: 1, end: 2)])
        try write(2, pass: .final, segments: [])
        try FileManager.default.removeItem(at: item(3).folder.appendingPathComponent(MeetingStore.transcriptFileName))
        var record = item(4).record
        record.state = .interrupted
        try MeetingStore.write(record, to: item(4).folder)
        library.refresh()
        await library.deleteExpiredAudio(.untilTranscribed, now: Date().addingTimeInterval(365 * day))
        XCTAssertTrue(library.items.allSatisfy { $0.audioSize != nil })
    }

    func testExpiredAudioGoes() async throws {
        try setTranscribed(0, at: Date().addingTimeInterval(-8 * day))
        await library.deleteExpiredAudio(.week)
        XCTAssertNil(item(0).audioSize)
        XCTAssertEqual(library.items.filter { $0.audioSize == nil }.count, 1)
    }

    func testAMeetingWithoutAudioStillExportsItsTranscriptAndRefusesTheRest() async throws {
        library.deleteAudio([item(0)])
        let downloads = root.appendingPathComponent("Downloads")
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        for format in [ExportFormat.markdown, .json] { await library.export(item(0), as: format, into: downloads) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: downloads.path).count, 2)
        await library.export(item(0), as: .audio, into: downloads)
        XCTAssertEqual(library.messages[ids[0]]?.title, "書き出せませんでした")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: downloads.path).count, 2)
        XCTAssertNoThrow(try MeetingExporter.makeZip(folder: item(0).folder, id: ids[0]))

        let transcript = library.transcript(of: item(0))
        library.retranscribe(item(0))
        XCTAssertEqual(library.messages[ids[0]]?.title, "清書し直せません")
        XCTAssertEqual(item(0).record.state, .done)
        XCTAssertEqual(library.transcript(of: item(0)), transcript)
    }

    func testTheQuestionSaysWhatIsLost() throws {
        XCTAssertEqual(Deletion(.meeting, of: [item(0), item(1)]).title, "2 件の会議を削除します")
        library.deleteAudio([item(1)])
        let audio = Deletion(.audio, of: [item(0), item(1)])
        XCTAssertEqual(audio.title, "1 件の会議の音声を削除します", "the one without audio does not count")
        XCTAssertTrue(audio.message.contains("文字起こしは残ります"))
        XCTAssertTrue(audio.message.contains("元に戻せません"))
        try FileManager.default.removeItem(at: item(2).folder.appendingPathComponent(MeetingStore.transcriptFileName))
        XCTAssertTrue(Deletion(.audio, of: [item(2)]).message.contains("何も残りません"))
        XCTAssertTrue(Deletion(.audio, of: [item(0), item(2)]).message.contains("まだない 1 件"))
    }
}
