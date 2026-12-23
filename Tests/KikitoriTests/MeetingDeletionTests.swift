import XCTest
@testable import Kikitori
@testable import MeetingCore

@MainActor
final class MeetingDeletionTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-delete-\(UUID().uuidString)")
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    private func items(_ ids: [String], in library: MeetingLibrary) -> [MeetingLibrary.Item] {
        library.items.filter { ids.contains($0.id) }
    }

    private func savedFolders() -> MeetingFolders { MeetingFolderStore(directory: root).load() }

    func testDeletingSeveralRemovesTheWholeFoldersAndForgetsWhereTheyWereFiled() throws {
        let (library, ids) = try DesignSnapshots.sampleLibrary(in: root)
        library.delete(items([ids[0], ids[1]], in: library))
        XCTAssertEqual(Set(library.items.map(\.id)), Set(ids.dropFirst(2)))
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("meetings").path)), Set(ids.dropFirst(2)))
        XCTAssertNil(savedFolders().meetings[ids[0]])
        XCTAssertEqual(savedFolders().folder(of: ids[3])?.name, "週次定例", "the others stay filed")
        XCTAssertNil(library.deletionError)
    }

    func testTheSizeCountsTheAudio() throws {
        let (library, ids) = try DesignSnapshots.sampleLibrary(in: root)
        let folder = items([ids[0]], in: library)[0].folder
        let before = MeetingStore.size(of: folder)
        try Data(count: 1_000_000).write(to: folder.appendingPathComponent(MeetingStore.micFileName))
        XCTAssertGreaterThanOrEqual(MeetingStore.size(of: folder) - before, 1_000_000)
    }

    func testAMeetingBeingRecordedOrTranscribedStaysAndSoDoTheOnesSelectedWithIt() throws {
        for (state, reason) in [(MeetingRecord.State.recording, "録音中の会議は削除できません"),
                                (.transcribing, "清書中の会議は削除できません")] {
            let (library, ids) = try DesignSnapshots.sampleLibrary(in: root.appendingPathComponent(state.rawValue))
            let busy = items([ids[1]], in: library)[0]
            var record = busy.record
            record.state = state
            try MeetingStore.write(record, to: busy.folder)
            library.refresh()

            let chosen = items([ids[0], ids[1]], in: library)
            XCTAssertEqual(library.deletionBlock(chosen), reason)
            library.delete(chosen)
            XCTAssertEqual(library.items.count, ids.count)
            XCTAssertNil(library.deletionBlock(items([ids[0]], in: library)))
        }
    }

    func testAMeetingThatCannotBeDeletedStaysInTheListWithTheReason() throws {
        let (library, ids) = try DesignSnapshots.sampleLibrary(in: root)
        let item = items([ids[0]], in: library)[0]
        // A folder that takes no changes.
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: item.folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: item.folder.path) }
        library.delete([item])
        XCTAssertNotNil(library.deletionError)
        XCTAssertEqual(library.items.count, ids.count)
        XCTAssertEqual(savedFolders().folder(of: ids[0])?.name, "週次定例")
    }
}
