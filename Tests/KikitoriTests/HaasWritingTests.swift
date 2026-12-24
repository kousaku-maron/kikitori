import SpeakerCues
import XCTest
@testable import Kikitori
@testable import MeetingCore

/// What the model on this Mac writes of a made-up sentence full of fillers. CI does not have the
/// model; README.md says how to pass it. The voice goes to a file, so nothing is heard.
final class HaasWritingTests: XCTestCase {
    private static let spoken = "えーと、来週の展示会は、参加者が三十人です。えーと、駐車場は、使えません。"

    func testTheFinalPassLeavesOutFillers() async throws {
        let chunk = AudioChunk(speaker: .other, startFrame: 0, samples: try Self.speech(Self.spoken))
        let result = try await transcriber().transcribe(chunk)
        check(result.lines.map(\.text).joined())
        XCTAssertEqual(result.words.map(\.start), result.words.map(\.start).sorted())
    }

    /// In the whole stretch the model leaves out the quiet voice, and it writes nothing for the noise.
    func testTheFinalPassHearsAQuietSentenceBetweenLoudOnes() async throws {
        let transcriber = try transcriber(), pause = [Float](repeating: 0, count: 6400)
        let loud = try ["来週の展示会は、参加者が三十人です。", "受付は九時に始めます。"].map { try Spoken.samples($0, voice: "Kyoko") }
        let quiet = try Spoken.samples("昨日の夜に直しておきました", voice: "Reed (Japanese (Japan))").map { $0 * 0.04 }
        var random = SystemRandomNumberGenerator()
        let noise = (0..<32_000).map { _ in Float.random(in: -0.05...0.05, using: &random) }
        for (between, expected) in [(quiet, true), (noise, false)] {
            let samples = loud[0] + pause + between + pause + loud[1]
            let once = try await transcriber.engine.run { try await $0.transcribeTimed(samples, mode: HaasTranscriber.mode) }.map(\.text).joined()
            XCTAssertFalse(once.contains("直して"), "the model hears it now without listening again: \(once)")
            let lines = try await transcriber.transcribe(AudioChunk(speaker: .other, startFrame: 0, samples: samples)).lines
            XCTAssertEqual(lines.count, expected ? 3 : 2, "\(lines.map(\.text))")
            XCTAssertEqual(lines.count == 3 && lines[1].text.contains("直しておきました"), expected, "\(lines.map(\.text))")
        }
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
        try Spoken.samples(text, voice: "Kyoko") + [Float](repeating: 0, count: 32_000)
    }
}
