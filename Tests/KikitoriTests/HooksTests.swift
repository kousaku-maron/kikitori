import Foundation
import XCTest

/// Without the hooks, a commit or a push is public before anybody checks it (docs/leak-checks.md).
final class HooksTests: XCTestCase {
    func testGitRunsTheHooksOfThisRepository() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["CI"] != nil, "CI pushes nothing")
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let check = Process(), pipe = Pipe()
        check.executableURL = root.appendingPathComponent("scripts/check-leaks.py")
        check.arguments = ["hooks"]
        check.standardOutput = pipe
        try check.run()
        let problem = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        check.waitUntilExit()
        XCTAssertEqual(check.terminationStatus, 0, problem)
    }
}
