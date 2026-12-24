import AVFoundation
import HaasCoreML
import KikitoriR2
import MeetAX
import MeetModel
import SpeakerCues
import SpeakerScenes
import XCTest
@testable import Kikitori
@testable import MeetingCore

/// Plays back readings instead of a browser.
private final class FakePage: MeetPageSource {
    var now: [Reading] = []
    var closed = false
    func look() -> [Reading] { now }
    func close() { closed = true }
}

/// Keeps what it was asked to transcribe, and writes one line for each chunk.
private final class ListeningTranscriber: Transcriber, @unchecked Sendable {
    let model = "listening"
    private let lock = NSLock()
    private var chunks: [AudioChunk] = []

    func transcribe(_ chunk: AudioChunk) async throws -> ChunkText {
        let text = lock.withLock {
            chunks.append(chunk)
            return "発言その\(chunks.count)です"
        }
        return ChunkText(lines: [TimedText(text: text, start: 0, end: chunk.duration)])
    }

    func heard(_ speaker: Speaker) -> [Range<Double>] {
        lock.withLock { chunks.filter { $0.speaker == speaker }.map { $0.start..<$0.start + $0.duration } }.sorted { $0.lowerBound < $1.lowerBound }
    }
}

/// Listens as the real one does, with a model that writes nothing, so that every sound is heard again.
private final class DeafTranscriber: Transcriber, @unchecked Sendable {
    let model = "deaf"
    private let lock = NSLock()
    private var heard: [[Float]] = []
    var listenings: [[Float]] { lock.withLock { heard } }

    func transcribe(_ chunk: AudioChunk) async throws -> ChunkText {
        guard chunk.speaker == .me else { return ChunkText() }
        return HaasLines.text(try await HaasTranscriber.pieces(of: chunk) { samples in
            self.lock.withLock { self.heard.append(samples) }
            return []
        })
    }
}

/// Writes down every sample it gets, so a test can look for the ones it must not get.
private final class SampleStream: LiveStream {
    static let lock = NSLock()
    nonisolated(unsafe) static var samples: [Float] = []
    private(set) var text = ""
    var ready: Bool { false }
    func push(_ samples: [Float]) { Self.lock.withLock { Self.samples += samples } }
    func step(final: Bool) -> Bool { false }
    func flush() -> String {
        text = "はい"
        return text
    }
}

private struct SampleTranscriber: Transcriber {
    let model = "samples"
    func transcribe(_ chunk: AudioChunk) async throws -> ChunkText { ChunkText() }
    func startLive() async throws -> LiveTracks { try LiveTracks(openStream: { SampleStream() }) }
}

private func tone(_ seconds: Double, _ level: Float) -> [Float] {
    (0..<Int(seconds * AudioChunk.rate)).map { level * sin(Float($0) * 0.2) }
}

private func reading(muted: Bool?, inCall: Bool = true) -> Reading {
    Reading(participants: [], speaking: [], inCall: inCall, micMuted: muted)
}

final class MuteTests: XCTestCase {
    private var folder: URL!
    private let record = MeetingRecord(id: "x", state: .done, startedAt: Date(timeIntervalSince1970: 0), endedAt: nil,
                                       sampleRate: 16_000, devices: .init(mic: "m", system: "s"))

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-mute-\(UUID().uuidString)/x")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }

    private func write(_ name: String, _ samples: [Float]) throws {
        let file = try createMonoCAF(url: folder.appendingPathComponent(name), sampleRate: AudioChunk.rate)
        writeMono(file, samples)
        ExtAudioFileDispose(file)
    }

    private func write(_ lines: String) throws {
        try Data(lines.utf8).write(to: folder.appendingPathComponent(MeetingStore.micStateFileName))
    }

    private func lines() -> String? {
        try? String(contentsOf: folder.appendingPathComponent(MeetingStore.micStateFileName), encoding: .utf8)
    }

    /// Both sides talk without a pause for 30 s, and I am muted from 10 to 20 s.
    private func writeMeeting(muted: String? = "{\"start\":0.2,\"state\":\"open\"}\n{\"start\":10,\"state\":\"muted\"}\n{\"start\":20,\"state\":\"open\"}\n") throws {
        for name in [MeetingStore.micEchoCancelledFileName, MeetingStore.systemFileName] { try write(name, tone(30, 0.2)) }
        try MeetingStore.write(record, to: folder)
        if let muted { try write(muted) }
    }

    private func finalPass(includeMuted: Bool = false) async throws -> ListeningTranscriber {
        let transcriber = ListeningTranscriber()
        _ = try await FinalTranscription.run(folder: folder, meetingId: "x", transcriber: transcriber, includeMuted: includeMuted,
                                             separateVoices: nil, progress: { _ in })
        return transcriber
    }

    private func check(_ found: [Range<Double>], _ expected: [Range<Double>], accuracy: Double = 0.03, line: UInt = #line) {
        XCTAssertEqual(found.count, expected.count, "\(found)", line: line)
        for (a, b) in zip(found, expected) {
            XCTAssertEqual(a.lowerBound, b.lowerBound, accuracy: accuracy, "\(found)", line: line)
            XCTAssertEqual(a.upperBound, b.upperBound, accuracy: accuracy, "\(found)", line: line)
        }
    }

    // MARK: The final pass

    @MainActor
    func testTheFinalPassLeavesOutWhatISaidWhileMuted() async throws {
        try writeMeeting()
        let heard = try await finalPass()
        check(heard.heard(.me), [0..<10, 20..<30])
        check(heard.heard(.other), [0..<30])
        let all = try await finalPass(includeMuted: true)
        check(all.heard(.me), [0..<30])
    }

    /// I shout while muted, right beside what is heard again.
    @MainActor
    func testWhatISaidWhileMutedIsNotHeardAgainEither() async throws {
        try writeMeeting(muted: "{\"start\":0.2,\"state\":\"open\"}\n{\"start\":5,\"state\":\"muted\"}\n{\"start\":25,\"state\":\"open\"}\n")
        try write(MeetingStore.micEchoCancelledFileName, tone(5, 0.1) + tone(20, 0.5) + tone(5, 0.1))
        let transcriber = DeafTranscriber()
        _ = try await FinalTranscription.run(folder: folder, meetingId: "x", transcriber: transcriber, separateVoices: nil, progress: { _ in })
        XCTAssertEqual(transcriber.listenings.count, 4, "both stretches, and each again")
        XCTAssertLessThan(transcriber.listenings.joined().map(abs).max() ?? 1, 0.11)
    }

    @MainActor
    func testAMeetingFromBeforeThisFileIsTranscribedAsAWhole() async throws {
        try writeMeeting(muted: nil)
        let heard = try await finalPass()
        check(heard.heard(.me), [0..<30])
        let library = MeetingLibrary(root: folder.deletingLastPathComponent(), folderStore: MeetingFolderStore(directory: folder))
        library.refresh()
        XCTAssertEqual(library.items.map(\.hasMutedTime), [false])
        try write("{\"start\":10,\"state\":\"muted\"}\n")
        library.refresh()
        XCTAssertEqual(library.items.map(\.hasMutedTime), [true])
    }

    /// The app crashed while I was muted, in the middle of a line.
    @MainActor
    func testARecordingThatBrokeOffWhileMutedStaysMutedToItsEnd() async throws {
        try writeMeeting(muted: "{\"start\":0.2,\"state\":\"open\"}\n{\"start\":10,\"state\":\"muted\"}\n{\"sta")
        let heard = try await finalPass()
        check(heard.heard(.me), [0..<10])
    }

    func testMutedFramesSayNothingAboutTheOthers() {
        // A quiet voice, and shouting to someone in the room while muted.
        let quiet: [Float] = (0..<500).map { $0 % 50 < 30 ? -54 : -80 }
        let levels = quiet + [Float](repeating: -10, count: 500) + quiet
        let muted = levels.indices.map { (500..<1000).contains($0) }
        let alone = SpeechActivity.speechFrames(track: quiet + quiet)
        XCTAssertTrue(alone.contains(true))
        let speech = SpeechActivity.speechFrames(track: levels, muted: muted)
        XCTAssertEqual(Array(speech[..<500] + speech[1000...]), alone)
        XCTAssertFalse(speech[500..<1000].contains(true))
        XCTAssertFalse(SpeechActivity.speechFrames(track: levels)[..<500].contains(true), "the shouting used to hide it")
        XCTAssertEqual(FinalSplitter.split(levels: quiet, muted: [Bool](repeating: false, count: 500)), FinalSplitter.split(levels: quiet))
    }

    func testNoChunkReachesAcrossAMutedMoment() {
        let levels = [Float](repeating: -20, count: 3000)
        for (from, to) in [(0, 1), (1000, 1001), (999, 1700), (2990, 3000)] {
            let muted = levels.indices.map { (from..<to).contains($0) }
            let chunks = FinalSplitter.split(levels: levels, muted: muted, maxChunk: 20)
            let mutedFrames = from * SpeechActivity.frame..<to * SpeechActivity.frame
            XCTAssertFalse(chunks.contains { $0.overlaps(mutedFrames) }, "\(from)")
            XCTAssertGreaterThan(chunks.map(\.count).reduce(0, +), (3000 - (to - from) - 30) * SpeechActivity.frame)
        }
    }

    // MARK: Live

    /// 16 kHz blocks as the echo canceller hands them out, with the call read every 200 ms. I talk all
    /// the time, louder while muted, and the page is 100 ms late.
    @MainActor
    private func play(to transcriber: Transcriber, seconds: Double, isMuted: (Double) -> Bool?) throws -> LiveTranscription {
        let mute = MuteWatch(folder: folder), page = FakePage()
        var recorded = 0.0
        let watch = MeetWatch(source: page, mute: mute, speakers: nil, recordedSeconds: { recorded })
        let live = LiveTranscription(transcriber: transcriber, meetingId: "x", folder: folder, mute: mute, record: { [record] in record })
        for block in 0..<Int(seconds * 20) {
            let start = Double(block) * 0.05
            recorded = start + 0.05
            if block % 4 == 0 {
                page.now = isMuted(recorded - 0.1).map { [reading(muted: $0)] } ?? []
                watch.look()
            }
            let level: Float = isMuted(start) == true ? 0.5 : 0.1
            live.onAudio(ProcessedAudio(me: [Float](repeating: level, count: 800), other: [Float](repeating: 0.2, count: 800), startFrame: Int64(block * 800)))
        }
        XCTAssertNil(watch.stop())
        XCTAssertTrue(page.closed)
        return live
    }

    private func wait(for condition: () -> Bool) async throws {
        for _ in 0..<400 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition())
    }

    @MainActor
    func testTheStreamNeverGetsWhatISaidWhileMuted() async throws {
        SampleStream.lock.withLock { SampleStream.samples = [] }
        // Two short switches, and a call that is out of sight for 2.4 s while muted.
        let live = try play(to: SampleTranscriber(), seconds: 30) { time in
            (12..<14.4).contains(time) ? nil : (5..<7).contains(time) || (10..<20).contains(time)
        }
        try await wait { live.segments.filter { $0.speaker == .me }.count == 2 }
        let samples = SampleStream.lock.withLock { SampleStream.samples }
        // Up to 0.6 s before each unmuting may get through, so that the first word is whole.
        XCTAssertLessThanOrEqual(samples.filter { $0 == 0.5 }.count, Int(1.4 * AudioChunk.rate))
        XCTAssertFalse(samples.contains(0), "zeros would pass for the noise of the room")
        live.cancel()
    }

    @MainActor
    func testWithoutAWatchedCallEverythingIsHeardAtOnce() {
        let mute = MuteWatch(folder: folder)
        let status = mute.status(at: 3)
        XCTAssertTrue(status.muted.isEmpty)
        XCTAssertEqual(status.settledUntil, .infinity)
        XCTAssertNil(lines())
    }

    // MARK: mic-state.jsonl

    func testChangesAreWrittenAsTheyHappenAndTheUserIsNotMutedAfterTheCall() throws {
        let mute = MuteWatch(folder: folder), page = FakePage()
        var time = 0.0
        let watch = MeetWatch(source: page, mute: mute, speakers: nil, recordedSeconds: { time })
        func look(until end: Double, _ now: [Reading]) {
            page.now = now
            while time < end - 0.01 { watch.look(); time += 0.2 }
        }
        look(until: 4, [reading(muted: false)])
        look(until: 8, [reading(muted: true)])
        XCTAssertEqual(lines(), "{\"start\":0.2,\"state\":\"open\"}\n{\"start\":3.6,\"state\":\"muted\"}\n", "a crash must not lose it")
        look(until: 12, [reading(muted: nil, inCall: false)])
        _ = watch.stop()
        XCTAssertEqual(lines(), "{\"start\":0.2,\"state\":\"open\"}\n{\"start\":3.6,\"state\":\"muted\"}\n{\"start\":7.2,\"state\":\"unknown\"}\n")
        XCTAssertEqual(mute.status(at: 13).settledUntil, .infinity)
    }

    func testMutingIsReadWithTheNamesTurnedOffAndTheNamesWithIt() throws {
        for names in [false, true] {
            let mute = MuteWatch(folder: folder), page = FakePage()
            var time = 0.0
            let speakers = names ? SpeakerCapture(folder: folder, started: .now, knownSelf: nil) : nil
            let watch = MeetWatch(source: page, mute: mute, speakers: speakers, recordedSeconds: { time })
            for i in 0..<10 {
                time = Double(i) * 0.2
                page.now = [Reading(participants: ["Aoki"], speaking: ["Aoki"], inCall: true, tiles: [Tile(name: "Aoki", bounds: nil)],
                                    micMuted: true, markers: [["\(i)"]])]
                watch.look()
            }
            _ = watch.stop()
            XCTAssertFalse(MeetingStore.readMutedTime(in: folder).isEmpty)
            let speakersFile = folder.appendingPathComponent(MeetingStore.speakersFileName).path
            if !names { XCTAssertFalse(FileManager.default.fileExists(atPath: speakersFile)) }
        }
    }

    /// The live names of a line are settled once the page was watched past it, so every look counts,
    /// also one that shows nothing new or no call at all.
    func testEveryLookMovesTheTimeUpToWhichTheNamesAreKnown() {
        let page = FakePage(), speakers = SpeakerCapture(folder: folder, started: .now, knownSelf: nil)
        let watch = MeetWatch(source: page, mute: MuteWatch(folder: folder), speakers: speakers, recordedSeconds: { 0 })
        let silent = reading(muted: true)
        let lit = Reading(participants: ["Aoki"], speaking: ["Aoki"], inCall: true, tiles: [Tile(name: "Aoki", bounds: nil)], micMuted: true)
        var watched = speakers.watched
        for (i, readings) in [[silent], [silent], [lit], [lit], [lit], [], []].enumerated() {
            page.now = readings
            watch.look()
            XCTAssertGreaterThan(speakers.watched, watched, "look \(i)")
            watched = speakers.watched
        }
        _ = watch.stop()
    }

    /// A recorded call through the app: the same stretches in mic-state.jsonl as in the package's tests.
    func testARecordedCallIsWrittenDown() throws {
        let scene = try XCTUnwrap(MicScene.all().first { $0.name == "mute-shortcut" })
        let mute = MuteWatch(folder: folder), page = FakePage()
        var time = 0.0
        let watch = MeetWatch(source: page, mute: mute, speakers: nil, recordedSeconds: { time })
        for look in try scene.looks() {
            (time, page.now) = (look.time, look.readings)
            watch.look()
        }
        _ = watch.stop()
        let written = MeetingStore.readMutedTime(in: folder).stretches, expected = try scene.mutedTime().stretches
        XCTAssertGreaterThan(written.count, 5)
        XCTAssertEqual(written.count, expected.count)
        for (a, b) in zip(written, expected) where b.upperBound.isFinite { check([a], [b], accuracy: 0.02) }
    }

    // MARK: Around it

    func testAPermissionForOtherAppsDoesNotCount() {
        XCTAssertFalse(MeetPageAccess.isAllowed(isTrusted: true, browsers: [false, false]), "macOS allows another app only")
        XCTAssertTrue(MeetPageAccess.isAllowed(isTrusted: true, browsers: [false, true]))
        XCTAssertTrue(MeetPageAccess.isAllowed(isTrusted: true, browsers: []), "no browser runs yet, so nobody can tell")
        XCTAssertFalse(MeetPageAccess.isAllowed(isTrusted: false, browsers: []))
    }

    func testTheExportedAudioIsSilentWhileIWasMuted() throws {
        try writeMeeting()
        try write(MeetingStore.systemFileName, tone(30, 0))
        let mix = try MeetingExporter.export(.audio, folder: folder, id: "x", into: folder)
        let samples = try readMonoTrack(mix).samples
        func loudest(_ seconds: Range<Double>) -> Float {
            samples[Int(seconds.lowerBound * AudioChunk.rate)..<Int(seconds.upperBound * AudioChunk.rate)].map(abs).max() ?? 0
        }
        XCTAssertGreaterThan(loudest(1..<9), 0.1)
        XCTAssertLessThan(loudest(10.2..<19.8), 0.001)
        XCTAssertGreaterThan(loudest(21..<29), 0.1)
        let mic = try readMonoTrack(folder.appendingPathComponent(MeetingStore.micEchoCancelledFileName)).samples
        XCTAssertGreaterThan(mic[16_000 * 15..<16_000 * 16].max() ?? 0, 0.1, "the recording itself stays whole")
    }

    func testWhenIWasMutedStaysOnThisMac() {
        XCTAssertFalse(R2Layout.isSyncedFileName(MeetingStore.micStateFileName))
    }
}
