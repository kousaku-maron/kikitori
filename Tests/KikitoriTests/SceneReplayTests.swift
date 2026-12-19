import AVFoundation
import MeetAX
import MeetModel
import SpeakerCues
import SpeakerScenes
import XCTest
@testable import Kikitori

/// Shows the app one look after another of a recorded call.
private final class ScenePage: MeetPageSource {
    var now: Reading?
    func look() -> Reading? { now }
    func close() {}
}

/// Answers with what Groq said when the scene was made.
private struct SavedReplies: Transcriber {
    let model = "saved"
    let reply: Scene.Reply

    func transcribe(_ chunk: AudioChunk, wordTimes: Bool) async throws -> WhisperResult {
        guard chunk.speaker == .other else { return WhisperResult(segments: []) }
        let piece = reply.piece(from: chunk.start, to: chunk.start + chunk.duration)
        return WhisperResult(segments: piece.segments.map {
            WhisperSegment(start: $0.start, end: $0.end, text: $0.text, noSpeechProb: $0.no_speech_prob,
                           avgLogprob: $0.avg_logprob, compressionRatio: $0.compression_ratio)
        }, words: wordTimes ? piece.words.map { WhisperWord(word: $0.word, start: $0.start, end: $0.end) } : [])
    }
}

/// The recorded calls through the whole app: the meeting page while recording, speakers.jsonl, the
/// voices told apart by the real models, and the names in transcript.json. No browser, no screen, no
/// network (Packages/MeetingSpeakers/Scenes/README.md).
final class SceneReplayTests: XCTestCase {
    func testScenesGetTheirNames() async throws {
        try await replay { SavedReplies(reply: $0.reply) }
    }

    /// The same with the model on this Mac, which CI does not have. `KIKITORI_HAAS_MODEL` is the
    /// folder of an installed model: ~/Library/Application Support/kikitori-dev/models/<revision>.
    func testScenesGetTheirNamesWithHaas() async throws {
        guard #available(macOS 15, *), let model = ProcessInfo.processInfo.environment["KIKITORI_HAAS_MODEL"] else {
            throw XCTSkip("no KIKITORI_HAAS_MODEL")
        }
        let engine = HaasEngine(directory: URL(fileURLWithPath: model))
        try await replay { _ in HaasTranscriber(engine: engine) }
    }

    private func replay(_ transcriber: (Scene) -> Transcriber) async throws {
        let separation = try VoiceSeparation.forTests()
        for scene in try Scene.all() {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-scene-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }

            let page = ScenePage()
            let capture = SpeakerCapture(source: page, folder: folder, started: .now, knownSelf: nil)
            for (time, reading) in try scene.readings() {
                page.now = reading
                capture.look(at: time)
            }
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
                                                              separateVoices: separation.voices, progress: { _ in })
            try MeetingStore.write(transcript, record: record, to: folder)

            let written = try XCTUnwrap(MeetingStore.readTranscript(in: folder)).visibleSegments.filter { $0.speaker == .other }
            let lines = written.map { NamedLine(name: $0.name, line: TimedText(text: $0.text, start: $0.start, end: $0.end)) }
            let score = Score(lines, truth: scene.truth)
            try score.check(.voices, of: scene) { XCTFail($0) }
            if ProcessInfo.processInfo.environment["KIKITORI_SCENE_LINES"] != nil {
                for line in lines { Score.say(String(format: "  %5.1f-%5.1f ", line.line.start, line.line.end) + "\(line.name ?? "相手") \(line.line.text)") }
            }
        }
    }
}
