import XCTest
@testable import MeetingCore

final class MeetingFoldersTests: XCTestCase {
    func testAMeetingIsInOneFolderAtATime() {
        var folders = MeetingFolders()
        let a = folders.create(named: "定例")
        let b = folders.create(named: "採用")
        folders.move("m1", to: a)
        folders.move("m1", to: b)
        XCTAssertEqual(folders.folder(of: "m1")?.name, "採用")
        XCTAssertFalse(folders.contains("m1", in: .folder(a)))
        XCTAssertTrue(folders.contains("m1", in: .folder(b)))
    }

    func testUnfilingPutsTheMeetingBackInUnfiled() {
        var folders = MeetingFolders()
        let a = folders.create(named: "定例")
        folders.move("m1", to: a)
        XCTAssertFalse(folders.contains("m1", in: .unfiled))
        folders.move("m1", to: nil)
        XCTAssertNil(folders.folder(of: "m1"))
        XCTAssertTrue(folders.contains("m1", in: .unfiled))
        XCTAssertTrue(folders.contains("m1", in: .all))
    }

    func testDeletingAFolderUnfilesItsMeetingsOnly() {
        var folders = MeetingFolders()
        let a = folders.create(named: "定例")
        let b = folders.create(named: "採用")
        folders.move("m1", to: a)
        folders.move("m2", to: b)
        folders.delete(a)
        XCTAssertEqual(folders.folders.map(\.name), ["採用"])
        XCTAssertTrue(folders.contains("m1", in: .unfiled))
        XCTAssertEqual(folders.folder(of: "m2")?.id, b)
    }

    func testMovingToAMissingFolderChangesNothing() {
        var folders = MeetingFolders()
        let a = folders.create(named: "定例")
        folders.move("m1", to: a)
        folders.move("m1", to: "gone")
        XCTAssertEqual(folders.folder(of: "m1")?.id, a)
    }

    func testBlankNamesGetDefaultsAndRenamingToBlankIsIgnored() {
        var folders = MeetingFolders()
        let a = folders.create(named: "  ")
        folders.create(named: "")
        XCTAssertEqual(folders.folders.map(\.name), ["新しいフォルダ", "新しいフォルダ 2"])
        folders.rename(a, to: " 定例 ")
        folders.rename(a, to: "   ")
        XCTAssertEqual(folders.folders.first?.name, "定例")
    }
}

final class MeetingFolderStoreTests: XCTestCase {
    private var directory: URL!
    private var store: MeetingFolderStore { MeetingFolderStore(directory: directory) }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func writeFile(_ text: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: store.file)
    }

    func testAMissingFileIsEmpty() {
        XCTAssertEqual(store.load(), MeetingFolders())
    }

    func testSavedFoldersLoadBackInOrderAndLeaveNoTemporaryFile() throws {
        var folders = MeetingFolders()
        let b = folders.create(named: "採用")
        folders.create(named: "定例")
        folders.move("20261218-101530", to: b)
        try store.save(folders)
        XCTAssertEqual(store.load(), folders)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [MeetingFolderStore.fileName])
    }

    func testReadsTheDocumentedFormat() throws {
        try writeFile("""
        {
          "version" : 1,
          "folders" : [ { "id" : "f1", "name" : "定例" } ],
          "meetings" : { "20261218-101530" : "f1" },
          "futureField" : true
        }
        """)
        let folders = store.load()
        XCTAssertEqual(folders.folders.map(\.name), ["定例"])
        XCTAssertEqual(folders.folder(of: "20261218-101530")?.id, "f1")
    }

    func testABrokenFileLoadsEmptyAndIsKeptAside() throws {
        try writeFile("{ not json")
        XCTAssertEqual(store.load(), MeetingFolders())
        let broken = directory.appendingPathComponent(MeetingFolderStore.brokenFileName)
        XCTAssertEqual(try String(contentsOf: broken, encoding: .utf8), "{ not json")
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.file.path))
    }

    func testANewerVersionIsNotOverwritten() throws {
        try writeFile(#"{"version":2,"folders":[],"meetings":{}}"#)
        XCTAssertEqual(store.load(), MeetingFolders())
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appendingPathComponent(MeetingFolderStore.brokenFileName).path))
    }

    func testDropsEntriesForMissingFoldersAndRepeatedFolderIDs() throws {
        try writeFile("""
        {"version":1,
         "folders":[{"id":"f1","name":"定例"},{"id":"f1","name":"重複"}],
         "meetings":{"m1":"f1","m2":"gone"}}
        """)
        let folders = store.load()
        XCTAssertEqual(folders.folders.map(\.name), ["定例"])
        XCTAssertEqual(folders.folder(of: "m1")?.id, "f1")
        XCTAssertTrue(folders.contains("m2", in: .unfiled))
    }
}
