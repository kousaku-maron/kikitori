import XCTest
@testable import Kikitori

@MainActor
final class ParticipantsTests: XCTestCase {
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
