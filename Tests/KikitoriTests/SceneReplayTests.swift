import AVFoundation
import SpeakerCues
import SpeakerScenes
import XCTest
@testable import Kikitori
@testable import MeetingCore

/// Answers with what the model wrote when the scene was made.
private struct SavedReplies: Transcriber {
    let model = "saved"
    let reply: Scene.Reply

    func transcribe(_ chunk: AudioChunk) async throws -> ChunkText {
        guard chunk.speaker == .other else { return ChunkText() }
        let piece = reply.piece(from: chunk.start, to: chunk.start + chunk.duration)
        return ChunkText(lines: piece.segments.map { TimedText(text: $0.text, start: $0.start, end: $0.end) },
                         words: piece.words.map { TimedText(text: $0.word, start: $0.start, end: $0.end) })
    }
}

/// The recorded calls through the whole app: the meeting page while recording, speakers.jsonl, the
/// voices told apart by the real models, and the names in transcript.json. No browser, no screen, no
/// network (Packages/MeetingSpeakers/Scenes/README.md).
final class SceneReplayTests: XCTestCase {
    // One test would keep one processor busy while the others wait.
    func testScenesGetTheirNames1() async throws { try await replaySaved(part: 0) }
    func testScenesGetTheirNames2() async throws { try await replaySaved(part: 1) }
    func testScenesGetTheirNames3() async throws { try await replaySaved(part: 2) }
    func testScenesGetTheirNames4() async throws { try await replaySaved(part: 3) }
    func testScenesGetTheirNames5() async throws { try await replaySaved(part: 4) }

    /// Replays every fifth scene.
    private func replaySaved(part: Int) async throws {
        let all = try Scene.all()
        try await replay(stride(from: part, to: all.count, by: 5).map { all[$0] }) { SavedReplies(reply: $0.reply) }
    }

    /// The same with the model itself, which CI does not have. `KIKITORI_HAAS_MODEL` is the
    /// folder of an installed model: ~/Library/Application Support/kikitori-dev/models/<revision>.
    func testScenesGetTheirNamesWithHaas() async throws {
        guard let model = ProcessInfo.processInfo.environment["KIKITORI_HAAS_MODEL"] else {
            throw XCTSkip("no KIKITORI_HAAS_MODEL")
        }
        let engine = HaasEngine(directory: URL(fileURLWithPath: model))
        try await replay(Scene.all()) { _ in HaasTranscriber(engine: engine) }
    }

    /// A list of terms rewrites words all over the calls, and nobody's name moves for it.
    func testScenesGetTheirNamesWithHaasAndTerms() async throws {
        guard let model = ProcessInfo.processInfo.environment["KIKITORI_HAAS_MODEL"] else {
            throw XCTSkip("no KIKITORI_HAAS_MODEL")
        }
        let terms = [("Meibo", "名簿"), ("Onsen Park", "温泉"), ("Tenji-X", "展示会"), ("Kokoku", "広告"), ("KAISATSU", "かいさつ"), ("Norvexa", "のるべくさ")]
            .compactMap { Term(written: $0.0, readings: $0.1) }
        let engine = HaasEngine(directory: URL(fileURLWithPath: model))
        let text = try await replay(Scene.all()) { _ in HaasTranscriber(engine: engine, terms: terms) }
        for term in terms.prefix(4) { XCTAssertTrue(text.contains(term.written), "\(term.written) is nowhere") }
        XCTAssertFalse(text.contains("Norvexa"), "nobody said it")
    }

    /// Returns all the text of the others.
    @discardableResult
    private func replay(_ scenes: [Scene], _ transcriber: (Scene) -> Transcriber) async throws -> String {
        var text = ""
        let separation = try VoiceSeparation.forTests()
        for scene in scenes {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-scene-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }

            let capture = SpeakerCapture(folder: folder, started: .now, knownSelf: nil)
            for (time, reading) in try scene.readings() { capture.look(reading, at: time) }
            capture.stop(duration: scene.about.seconds)

            let other = try readMonoTrack(scene.folder.appendingPathComponent("other.m4a"))
            XCTAssertEqual(other.rate, AudioChunk.rate)
            for (name, samples) in [(MeetingStore.systemFileName, other.samples),
                                    (MeetingStore.micEchoCancelledFileName, [Float](repeating: 0, count: other.samples.count))] {
                let file = try createMonoCAF(url: folder.appendingPathComponent(name), sampleRate: other.rate)
                writeMono(file, samples)
                ExtAudioFileDispose(file)
            }
            let record = MeetingRecord(id: scene.name, state: .done, startedAt: Date(timeIntervalSince1970: 0), endedAt: nil,
                                       sampleRate: 16_000, devices: .init(mic: "m", system: "s"))
            let transcript = try await FinalTranscription.run(folder: folder, meetingId: scene.name, transcriber: transcriber(scene),
                                                              separateVoices: separation.voices, voiceprints: separation.voiceprints, progress: { _ in })
            try MeetingStore.write(transcript, record: record, to: folder)

            let written = try XCTUnwrap(MeetingStore.readTranscript(in: folder)).visibleSegments.filter { $0.speaker == .other }
            let lines = written.map { NamedLine(name: $0.name, line: TimedText(text: $0.text, start: $0.start, end: $0.end)) }
            text += lines.map(\.line.text).joined()
            let score = Score(lines, truth: scene.truth)
            try score.check(.voices, of: scene) { XCTFail($0) }
            if ProcessInfo.processInfo.environment["KIKITORI_SCENE_LINES"] != nil {
                for line in lines { Score.say(String(format: "  %5.1f-%5.1f ", line.line.start, line.line.end) + "\(line.name ?? "相手") \(line.line.text)") }
            }
        }
        return text
    }
}
