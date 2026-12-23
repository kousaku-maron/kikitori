import CryptoKit
import XCTest
@testable import Kikitori

/// Speech for the tests to listen to. `say -o` writes a file and plays nothing.
enum Spoken {
    /// `text` at 16 kHz. `say` takes a second for each line, so what it said before is kept in
    /// .deps/spoken, for the same words, the same voice, and the same macOS.
    static func samples(_ text: String, voice: String) throws -> [Float] {
        let system = ProcessInfo.processInfo.operatingSystemVersionString
        let name = SHA256.hash(data: Data("\(system)\n\(voice)\n\(text)".utf8)).map { String(format: "%02x", $0) }.joined()
        let kept = folder.appendingPathComponent("\(name).wav")
        if let samples = try? readMonoTrack(kept).samples, !samples.isEmpty { return samples }

        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // `say` hangs when several run at once, and each test may be a process of its own.
        let lock = open(folder.appendingPathComponent("lock").path, O_CREAT | O_RDWR, 0o644)
        flock(lock, LOCK_EX)
        defer { close(lock) }
        if let samples = try? readMonoTrack(kept).samples, !samples.isEmpty { return samples }

        let file = folder.appendingPathComponent("\(name)-new.wav")
        defer { try? FileManager.default.removeItem(at: file) }
        for _ in 1...3 {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
            process.arguments = ["-v", voice, "-o", file.path, "--file-format=WAVE", "--data-format=LEI16@16000", text]
            let done = XCTestExpectation(description: "say \(voice)")
            process.terminationHandler = { _ in done.fulfill() }
            try process.run()
            guard XCTWaiter().wait(for: [done], timeout: 30) == .completed else {
                process.terminate()
                continue
            }
            XCTAssertEqual(process.terminationStatus, 0, "say -v \(voice)")
            let samples = try readMonoTrack(file).samples
            if process.terminationStatus == 0 { _ = rename(file.path, kept.path) }
            return samples
        }
        throw XCTSkip("say did not finish")
    }

    private static let folder = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent(".deps/spoken")
}
