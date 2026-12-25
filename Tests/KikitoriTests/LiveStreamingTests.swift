import AVFoundation
import HaasCoreML
import MeetAX
import MeetModel
import XCTest
@testable import Kikitori
@testable import MeetingCore

/// For the tests that never listen live.
extension Transcriber {
    func startLive() async throws -> LiveTracks { throw TranscriptionError.modelFailed("not live") }
}

/// Writes one letter for every 0.2 s of audio, 0.8 s behind, as the real stream lags.
final class LetterStream: LiveStream {
    private var samples = 0
    private(set) var text = ""
    var pieces: [TimedPiece] { text.enumerated().map { TimedPiece(text: String($1), start: Double($0) * 0.2, end: Double($0 + 1) * 0.2) } }
    var ready: Bool { Double(samples) / AudioChunk.rate > Double(text.count + 1) * 0.2 + 0.8 }
    func push(_ samples: [Float]) { self.samples += samples.count }
    func step(final: Bool) -> Bool {
        guard ready else { return false }
        text += "あいうえおかきくけこ".map(String.init)[text.count % 10]
        return true
    }
    func flush() -> String {
        while step(final: true) {}
        return text
    }
}

private struct LetterTranscriber: Transcriber {
    struct Broken: Error {}
    let model = "letters"
    var loads = true
    var breaks = false
    func transcribe(_ chunk: AudioChunk) async throws -> ChunkText { ChunkText() }
    func startLive() async throws -> LiveTracks {
        guard loads else { throw TranscriptionError.modelFailed("sample") }
        return try LiveTracks(openStream: { [breaks] in
            if breaks { throw Broken() }
            return LetterStream()
        })
    }
}

/// A call of three, where I am muted and one of the others may be lit.
private final class TurnsPage: MeetPageSource {
    var lit: String?
    private var looks = 0

    init(lit: String? = nil) { self.lit = lit }

    func look() -> [Reading] {
        looks += 1
        let people = ["Aoki", "Baba", "Chiba"]
        return [Reading(participants: people, speaking: lit.map { [$0] } ?? [], inCall: true,
                        tiles: people.map { Tile(name: $0, bounds: nil) }, muted: ["Chiba"], micMuted: true, markers: [["\(looks)"]])]
    }
    func close() {}
}

private func sound(_ seconds: Double, loud: Bool) -> [Float] {
    let level: Float = loud ? 0.2 : 0.0001
    let count = Int(seconds * AudioChunk.rate)
    return (0..<count).map { index in level * sin(Float(index) * 0.2) }
}

private extension LiveTracks {
    func advance(_ audio: ProcessedAudio) async throws -> Update {
        try await advance(LiveAudio(me: [.heard(audio.me, start: Int(audio.startFrame))], other: audio.other, otherStart: Int(audio.startFrame)))
    }
}

/// Both tracks in the 50 ms blocks that the echo canceller hands out.
private func blocks(me: [Float], other: [Float]) -> [ProcessedAudio] {
    let count = min(me.count, other.count)
    return stride(from: 0, to: count, by: 800).map { (start: Int) -> ProcessedAudio in
        let range = start..<min(start + 800, count)
        return ProcessedAudio(me: Array(me[range]), other: Array(other[range]), startFrame: Int64(start))
    }
}

final class LiveTracksTests: XCTestCase {
    func testALineGrowsWhileSomeoneSpeaksAndEndsOnceAtAPause() async throws {
        let tracks = try LiveTracks(openStream: { LetterStream() })
        let me = sound(2, loud: false) + sound(4, loud: true) + sound(3, loud: false)
        var grown: [String] = [], ended: [TranscriptSegment] = [], firstShown: Double?
        for block in blocks(me: me, other: sound(9, loud: false)) {
            let update = try await tracks.advance(block)
            XCTAssertTrue((update.open + update.ended).allSatisfy { $0.speaker == .me }, "the other side is silent")
            if let open = update.open.first {
                XCTAssertEqual(open.start, 2, accuracy: 0.15)
                if grown.last != open.text { grown.append(open.text) }
                firstShown = firstShown ?? Double(block.startFrame) / AudioChunk.rate
            }
            ended += update.ended
        }
        XCTAssertGreaterThan(grown.count, 10)
        XCTAssertTrue(zip(grown, grown.dropFirst()).allSatisfy { $1.hasPrefix($0) }, "what is written stays")
        XCTAssertEqual(firstShown ?? 0, 3.2, accuracy: 0.5)
        XCTAssertEqual(ended.count, 1)
        XCTAssertEqual(ended.first?.end ?? 0, 6, accuracy: 0.2)
    }

    func testTheTextIsMadeReadableWhileItGrows() async throws {
        let tracks = try LiveTracks(openStream: { LetterStream() }, written: { "〔\($0)〕" })
        var shown: [TranscriptSegment] = []
        for block in blocks(me: sound(3, loud: true) + sound(2, loud: false), other: sound(5, loud: false)) {
            let update = try await tracks.advance(block)
            shown += update.open + update.ended
        }
        XCTAssertGreaterThan(shown.count, 3)
        XCTAssertTrue(shown.allSatisfy { $0.text.hasPrefix("〔") })
    }

    func testBothSidesAreWrittenAtTheSameTime() async throws {
        let tracks = try LiveTracks(openStream: { LetterStream() })
        var speakers: Set<Speaker> = []
        for block in blocks(me: sound(3, loud: true), other: sound(3, loud: true)) {
            let update = try await tracks.advance(block)
            if update.open.count == 2 { speakers.formUnion(update.open.map(\.speaker)) }
        }
        XCTAssertEqual(speakers, [.me, .other])
    }
}

final class LiveLinesTests: XCTestCase {
    private func line(_ speaker: Speaker, _ start: Double, _ end: Double, _ text: String) -> TranscriptSegment {
        TranscriptSegment(speaker: speaker, start: start, end: end, text: text)
    }

    func testMyLineThatRepeatsTheOthersDisappearsOnceTheirsIsThere() {
        var lines = LiveLines()
        lines.apply(.init(ended: [], open: [line(.me, 10, 11, "来週の水曜日")]))
        XCTAssertNil(lines.all[0].dropped)
        lines.apply(.init(ended: [line(.me, 10, 12, "来週の水曜日に")], open: [line(.other, 9.8, 12, "来週の水曜日に")]))
        XCTAssertEqual(lines.all.first { $0.speaker == .me }?.dropped, .echo)
    }

    func testEveryEndedLineIsKeptOnceInALongMeeting() {
        var lines = LiveLines()
        for i in 0..<200 {
            let start = Double(i) * 5
            lines.apply(.init(ended: [line(.other, start, start + 4, "発言その\(i)")], open: []))
        }
        lines.apply(.init(ended: [], open: [line(.me, 1001, 1002, "はい、そうです")]))
        XCTAssertEqual(lines.all.map(\.text), (0..<200).map { "発言その\($0)" } + ["はい、そうです"])
    }
}

@MainActor
final class LiveTranscriptionTests: XCTestCase {
    private func start(_ transcriber: Transcriber) throws -> (LiveTranscription, URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-live-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let record = MeetingRecord(id: "x", state: .recording, startedAt: Date(timeIntervalSince1970: 0), endedAt: nil,
                                   sampleRate: 16_000, devices: .init(mic: "m", system: "s"))
        return (LiveTranscription(transcriber: transcriber, meetingId: "x", folder: folder, mute: MuteWatch(folder: folder), record: { record }), folder)
    }

    private func wait(for condition: () -> Bool) async throws {
        for _ in 0..<400 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition())
    }

    func testStreamsWhatWasSaidBeforeTheModelWasReadyAndSavesEndedLines() async throws {
        let (live, folder) = try start(LetterTranscriber())
        XCTAssertFalse(live.isReady)
        for block in blocks(me: sound(6, loud: false), other: sound(3, loud: true) + sound(3, loud: false)) { live.onAudio(block) }
        try await wait { MeetingStore.readTranscript(in: folder) != nil }
        XCTAssertTrue(live.isReady)
        let saved = try XCTUnwrap(MeetingStore.readTranscript(in: folder))
        XCTAssertEqual(saved.pass, .live)
        XCTAssertEqual(saved.segments.map(\.speaker), [.other])
        XCTAssertEqual(saved.segments.first?.start ?? 9, 0, accuracy: 0.15)
    }

    /// Aoki speaks for 3 s, and Baba goes on without a pause. The text is there before any name.
    func testTheLinesOfTheOthersGetTheirNamesAfterTheText() async throws {
        let (live, folder) = try start(LetterTranscriber())
        let page = TurnsPage()
        let capture = SpeakerCapture(folder: folder, started: .now, knownSelf: "Chiba")
        live.name(from: capture)
        for block in blocks(me: sound(9, loud: false), other: sound(6, loud: true) + sound(3, loud: false)) { live.onAudio(block) }
        try await wait { MeetingStore.readTranscript(in: folder) != nil }
        XCTAssertEqual(live.segments.map(\.name), [nil])
        let text = live.segments[0].text, bubble = ChatLine.lines(live.segments)[0].id

        for i in 0..<50 {
            page.lit = i < 17 ? "Aoki" : i < 32 ? "Baba" : nil
            capture.look(Reading.believed(page.look()), at: Double(i) * 0.2)
        }
        try await wait { live.segments.count == 2 }
        XCTAssertEqual(live.segments.map(\.name), ["Aoki", "Baba"])
        XCTAssertEqual(live.segments.map(\.text).joined(), text)
        XCTAssertEqual(live.segments[1].start, 2.9, accuracy: 0.8, "the nearest start of what macOS takes for a word")
        XCTAssertEqual(ChatLine.lines(live.segments)[0].id, bubble, "its bubble stays where it is")
        XCTAssertEqual(live.transcript.segments.map(\.name), ["Aoki", "Baba"])
    }

    /// The whole way through a recording: the page gives the live text its names, and mutes me.
    func testARecordingNamesItsLiveLinesAndLeavesOutWhatISayWhileMuted() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-live-\(UUID().uuidString)")
        let earlier = root.appendingPathComponent("earlier")
        try FileManager.default.createDirectory(at: earlier, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        for (name, samples) in [(MeetingStore.micFileName, sound(1, loud: false) + sound(4, loud: true)),
                                (MeetingStore.systemFileName, sound(2, loud: true) + sound(3, loud: false))] {
            let file = try createMonoCAF(url: earlier.appendingPathComponent(name), sampleRate: AudioChunk.rate)
            writeMono(file, samples)
            ExtAudioFileDispose(file)
        }
        let library = MeetingLibrary(root: root.appendingPathComponent("meetings"), folderStore: MeetingFolderStore(directory: root),
                                     makeTranscriber: { .success(LetterTranscriber()) })
        let recorder = Recorder(library: library, source: { try ReplaySource(from: earlier, into: $0) }, page: TurnsPage(lit: "Aoki"))
        await recorder.toggle()
        guard case .recording(let session) = recorder.phase, let live = session.live else { return XCTFail("not recording") }
        try await wait { live.segments.contains { $0.name == "Aoki" } }
        try await wait { FileManager.default.fileExists(atPath: session.folder.appendingPathComponent(MeetingStore.micStateFileName).path) }
        try await Task.sleep(for: .seconds(2))
        XCTAssertEqual(Set(live.segments.map(\.speaker)), [.other])
        recorder.stop()
        library.prepareToQuit()
        XCTAssertEqual(MeetingStore.readMutedTime(in: session.folder).stretches.count, 1)
    }

    func testAModelThatFailsSaysSoAndKeepsWhatThereIs() async throws {
        for transcriber in [LetterTranscriber(loads: false), LetterTranscriber(breaks: true)] {
            let (live, _) = try start(transcriber)
            for block in blocks(me: sound(2, loud: false), other: sound(2, loud: true)) { live.onAudio(block) }
            try await wait { live.error != nil }
            XCTAssertTrue(live.isReady)
            XCTAssertEqual(live.error?.title, "録音は続いています")
        }
    }
}

final class FollowsEndTests: XCTestCase {
    func testScrollingUpStopsFollowingUntilTheEndIsReachedAgain() {
        var follow = FollowsEnd()
        follow.moved(top: 0, bottom: 300, height: 500)
        XCTAssertTrue(follow.isOn, "everything fits")
        follow.moved(top: 0, bottom: 560, height: 500)
        XCTAssertTrue(follow.isOn, "a line was added, and the list has not scrolled yet")
        follow.moved(top: -60, bottom: 500, height: 500)
        XCTAssertTrue(follow.isOn)
        follow.moved(top: -20, bottom: 540, height: 500)
        XCTAssertFalse(follow.isOn, "the user scrolled up")
        follow.moved(top: -20, bottom: 620, height: 500)
        XCTAssertFalse(follow.isOn, "more lines must not pull the reader down")
        follow.moved(top: -120, bottom: 510, height: 500)
        XCTAssertTrue(follow.isOn, "back at the end")
    }
}

final class LiveChatLineTests: XCTestCase {
    func testALineKeepsItsIdentityWhileItGrowsAndNoTwoLinesShareOne() {
        func id(_ end: Double, _ text: String) -> String {
            ChatLine.lines([TranscriptSegment(speaker: .me, start: 1, end: end, text: text)])[0].id
        }
        XCTAssertEqual(id(2, "今日"), id(5, "今日はよろしく"))
        let same = [Speaker.other, .me, .other].map { TranscriptSegment(speaker: $0, start: 1, end: 1, text: "はい") }
        XCTAssertEqual(Set(ChatLine.lines(same).map(\.id)).count, 3)
    }
}
