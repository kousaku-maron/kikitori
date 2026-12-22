import SpeakerCues
import XCTest
@testable import Kikitori

/// What the model on this Mac writes of a made-up sentence full of fillers. CI does not have the
/// model; README.md says how to pass it. The voice goes to a file, so nothing is heard.
@available(macOS 15, *)
final class HaasWritingTests: XCTestCase {
    private static let spoken = "えーと、来週の展示会は、参加者が三十人です。えーと、駐車場は、使えません。"

    func testTheFinalPassLeavesOutFillers() async throws {
        let chunk = AudioChunk(speaker: .other, startFrame: 0, samples: try Self.speech(Self.spoken))
        let result = try await transcriber().transcribe(chunk, wordTimes: true)
        check(result.segments.map(\.text).joined())
        XCTAssertEqual(result.words.map(\.start), result.words.map(\.start).sorted())
    }

    func testTheLiveTextLeavesThemOutAndOnlyGrows() async throws {
        let live = try await transcriber().startLive(), samples = try Self.speech(Self.spoken), block = 1600
        var ended: [TranscriptSegment] = [], open: [Double: String] = [:]
        for start in stride(from: 0, to: samples.count, by: block) {
            let piece = Array(samples[start..<min(start + block, samples.count)])
            let update = try await live.advance(LiveAudio(me: [], other: piece, otherStart: start))
            for line in update.ended + update.open {
                XCTAssertTrue(line.text.hasPrefix(open[line.start] ?? ""), "\(open[line.start] ?? "") became \(line.text)")
                open[line.start] = line.text
            }
            ended += update.ended
        }
        check(ended.map(\.text).joined())
    }

    private func check(_ text: String, line: UInt = #line) {
        for filler in ["えー", "ええと", "えっと"] { XCTAssertFalse(text.contains(filler), text, line: line) }
        // The number and the 「ません」 are what must not get lost.
        XCTAssertTrue(text.contains("30") || text.contains("三十"), text, line: line)
        for kept in ["来週の展示会", "使えません"] { XCTAssertTrue(text.contains(kept), text, line: line) }
    }

    private func transcriber() throws -> HaasTranscriber {
        guard let model = ProcessInfo.processInfo.environment["KIKITORI_HAAS_MODEL"] else { throw XCTSkip("no KIKITORI_HAAS_MODEL") }
        return HaasTranscriber(engine: HaasEngine(directory: URL(fileURLWithPath: model)))
    }

    /// `text` at 16 kHz, with two seconds of silence after it that end the phrase.
    static func speech(_ text: String) throws -> [Float] {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-say-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: file) }
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-v", "Kyoko", "-o", file.path, "--data-format=LEI16@16000", text]
        try say.run()
        say.waitUntilExit()
        return try readMonoTrack(file).samples + [Float](repeating: 0, count: 32_000)
    }
}
