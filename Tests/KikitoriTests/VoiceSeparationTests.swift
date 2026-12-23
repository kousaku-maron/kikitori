import AVFoundation
import SpeakerCues
import XCTest
@testable import Kikitori

extension VoiceSeparation {
    /// With the models scripts/fetch-voice-models.sh fetched.
    static func forTests() throws -> VoiceSeparation {
        let models = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".deps/voice-models")
        if !FileManager.default.fileExists(atPath: models.path) {
            if ProcessInfo.processInfo.environment["CI"] != nil { XCTFail("CI must run scripts/fetch-voice-models.sh first") }
            throw XCTSkip("run scripts/fetch-voice-models.sh")
        }
        return VoiceSeparation(models: models)
    }
}

/// The real models on synthetic speech. `say -o` writes files and plays nothing.
final class VoiceSeparationTests: XCTestCase {

    func testThreeVoicesAreToldApart() async throws {
        let separation = try VoiceSeparation.forTests()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-voices-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let lines = [
            ("Samantha", "Good morning. Let me start with the progress from last week, and then we can look at the plan for the next month."),
            ("Ralph", "Thank you. The release is still on schedule for Wednesday, and the tests have not found any serious problems."),
            ("Kathy", "I have one question about the budget. Can we decide today how much of it goes to hiring new people?"),
            ("Ralph", "That depends on the numbers for this quarter. I will send them to everybody before the end of the day."),
            ("Samantha", "Good. Then we will decide on Friday, when all of us have had some time to read them."),
            ("Kathy", "That works for me. I will also prepare a short list of the roles that we need to fill first."),
        ]
        var samples = [Float](repeating: 0, count: 8_000)
        var spoken: [(voice: String, start: Double, end: Double)] = []
        for (index, line) in lines.enumerated() {
            let clip = try say(line.1, voice: line.0, to: folder.appendingPathComponent("\(index).wav"))
            let start = Double(samples.count) / 16_000
            samples += clip
            spoken.append((line.0, start, Double(samples.count) / 16_000))
            samples += [Float](repeating: 0, count: 6_400)
        }
        let track = folder.appendingPathComponent("system.caf")
        try write(samples, to: track)

        let voices = try await separation.voices(in: track, people: 1)
        XCTAssertEqual(Set(voices.compactMap(\.voice)), ["1", "2", "3"])
        XCTAssertTrue(voices.allSatisfy { $0.source == .voice })
        // Each line belongs to one voice, and each person to one voice.
        var voiceOf: [String: Set<String>] = [:]
        for (person, start, end) in spoken {
            var heard: [String: Double] = [:]
            for cue in voices { heard[cue.voice!, default: 0] += max(0, min(cue.end, end) - max(cue.start, start)) }
            let (voice, seconds) = try XCTUnwrap(heard.max { $0.value < $1.value }.map { ($0.key, $0.value) })
            XCTAssertGreaterThan(seconds, 0.8 * (end - start), "\(person) at \(start)")
            voiceOf[person, default: []].insert(voice)
        }
        XCTAssertEqual(voiceOf.values.map(\.count), [1, 1, 1], "\(voiceOf)")
        XCTAssertEqual(Set(voiceOf.values.flatMap { $0 }).count, 3, "\(voiceOf)")
    }

    /// Three samples of each voice name the lines that follow, down to a short one.
    func testAVoiceprintTellsWhoSpeaks() throws {
        let separation = try VoiceSeparation.forTests()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-prints-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let known = [
            "Good morning. Let me start with the progress from last week.",
            "The release is still on schedule for Wednesday, and the tests are fine.",
            "I will send the numbers to everybody before the end of the day.",
        ]
        var samples = [Float](repeating: 0, count: 8_000), cues: [SpeakerCue] = [], asked: [(who: String, line: TimedText)] = []
        for (index, text) in (known + ["We can decide on Friday, when all of us have read them.", "That works for me."]).enumerated() {
            for (name, voice) in [("Aoki", "Samantha"), ("Baba", "Ralph")] {
                let start = Double(samples.count) / 16_000
                samples += try say(text, voice: voice, to: folder.appendingPathComponent("\(index)-\(name).wav"))
                let end = Double(samples.count) / 16_000
                samples += [Float](repeating: 0, count: 32_000)
                if index < known.count { cues.append(SpeakerCue(start: start, end: end, who: .person(name), source: .ax)) }
                else { asked.append((name, TimedText(text: text, start: start, end: end))) }
            }
        }
        let track = folder.appendingPathComponent("system.caf")
        try write(samples, to: track)

        let voices = KnownVoices(cues: cues, print: try separation.voiceprints(of: track))
        let lines = asked.map(\.line)
        XCTAssertEqual(SpeakerNamer(cues: cues).lines(segments: lines, words: lines).flatMap { $0.map(\.name) }, [nil, nil, nil, nil], "no mark was on")
        XCTAssertEqual(SpeakerNamer(cues: cues).lines(segments: lines, words: lines, voices: voices).flatMap { $0.map(\.name) }, asked.map(\.who))
        XCTAssertNil(try separation.voiceprints(of: track)(1, 1.02), "too short")
    }

    func testSilenceHasNoVoices() async throws {
        let track = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: track) }
        try write([Float](repeating: 0, count: 16_000 * 12), to: track)
        let voices = try await VoiceSeparation.forTests().voices(in: track, people: 1)
        XCTAssertEqual(voices, [])
    }

    /// Measures instead of testing: KIKITORI_VOICE_EVAL=<folder> writes <name>.hyp.rttm next to
    /// every <name>.wav in it and prints the time each took (experiments/voices/README.md).
    /// KIKITORI_VOICE_PEOPLE is the least number of voices.
    func testWriteRTTMs() async throws {
        guard let folder = ProcessInfo.processInfo.environment["KIKITORI_VOICE_EVAL"] else { throw XCTSkip("no KIKITORI_VOICE_EVAL") }
        let separation = try VoiceSeparation.forTests()
        let people = ProcessInfo.processInfo.environment["KIKITORI_VOICE_PEOPLE"].flatMap(Int.init) ?? 1
        for track in try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: folder), includingPropertiesForKeys: nil)
            .filter({ $0.pathExtension == "wav" }).sorted(by: { $0.path < $1.path }) {
            let started = ContinuousClock.now
            let voices = try await separation.voices(in: track, people: people)
            let name = track.deletingPathExtension().lastPathComponent
            print("\(name): \((ContinuousClock.now - started) / .seconds(1)) s")
            let rttm = voices.map { "SPEAKER \(name) 1 \($0.start) \($0.end - $0.start) <NA> <NA> \($0.voice!) <NA> <NA>\n" }.joined()
            try Data(rttm.utf8).write(to: track.deletingPathExtension().appendingPathExtension("hyp.rttm"))
        }
    }

    private func write(_ samples: [Float], to file: URL) throws {
        let track = try createMonoCAF(url: file, sampleRate: AudioChunk.rate)
        writeMono(track, samples)
        ExtAudioFileDispose(track)
    }

    private func say(_ text: String, voice: String, to file: URL) throws -> [Float] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        process.arguments = ["-v", voice, "-o", file.path, "--file-format=WAVE", "--data-format=LEI16@16000", text]
        let done = expectation(description: "say \(voice)")
        process.terminationHandler = { _ in done.fulfill() }
        try process.run()
        // `say` was once seen to hang while several ran at once.
        guard XCTWaiter().wait(for: [done], timeout: 60) == .completed else {
            process.terminate()
            throw XCTSkip("say did not finish")
        }
        XCTAssertEqual(process.terminationStatus, 0, "say -v \(voice)")
        return try readMonoTrack(file).samples
    }
}
