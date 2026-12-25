import AVFoundation
import XCTest
@testable import Kikitori
@testable import MeetingCore

/// Takes the clips and makes no sound.
@MainActor
final class SilentOutput: VoiceOutput {
    private(set) var clips: [VoiceClip] = []
    private(set) var isPlaying = false
    private var ended: (@MainActor () -> Void)?
    var error: Error?

    /// The last clip as 「mic.aec.caf 19.0-32.5」.
    var last: String? { clips.last.map { "\($0.file.lastPathComponent) \($0.start)-\($0.end)" } }

    func play(_ clip: VoiceClip, ended: @escaping @MainActor () -> Void) throws {
        if let error { throw error }
        clips.append(clip)
        (isPlaying, self.ended) = (true, ended)
    }

    func stop() { (isPlaying, ended) = (false, nil) }

    func reachEnd() {
        isPlaying = false
        ended?()
    }
}

@MainActor
final class VoicePlayerTests: XCTestCase {
    private var root: URL!
    private var library: MeetingLibrary!
    private var item: MeetingLibrary.Item!
    private let output = SilentOutput()

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-play-\(UUID().uuidString)")
        library = try Self.libraryWithAudio(in: root)
        item = library.items[0]
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    /// The sample meetings; the newest has three tracks.
    static func libraryWithAudio(in root: URL) throws -> MeetingLibrary {
        let (library, ids) = try DesignSnapshots.sampleLibrary(in: root)
        for name in MeetingStore.audioFileNames { try Data(count: 1000).write(to: root.appendingPathComponent("meetings/\(ids[0])/\(name)")) }
        library.refresh()
        return library
    }

    private func player(_ recorder: Recorder? = nil) -> VoicePlayer {
        VoicePlayer(recorder: recorder ?? Recorder(library: library), library: library, output: output)
    }

    private func lines() -> [ChatLine] { ChatLine.lines(library.transcript(of: item)?.visibleSegments ?? []) }

    func testABubblePlaysOnItsOwnTrackUntilItsEndOrASecondPress() throws {
        let player = player(), lines = lines()
        player.toggle(lines[0], of: item.id, in: item.folder)
        XCTAssertEqual(output.last, "system.caf 11.5-18.3")
        XCTAssertEqual(player.playing?.bubble.line, lines[0].id)
        player.toggle(lines[1], of: item.id, in: item.folder)
        XCTAssertEqual(output.last, "mic.aec.caf 19.0-32.5", "another bubble takes over")
        XCTAssertEqual(player.playing?.bubble.line, lines[1].id)
        player.toggle(lines[1], of: item.id, in: item.folder)
        XCTAssertFalse(output.isPlaying)
        XCTAssertNil(player.playing)
        player.toggle(lines[1], from: 1, of: item.id, in: item.folder)
        XCTAssertEqual(output.last, "mic.aec.caf 25.7-32.5", "from its second line")
        output.reachEnd()
        XCTAssertNil(player.playing)
    }

    func testNothingPlaysOnceARecordingStarts() throws {
        let output = output
        var playedIntoTheRecording: Bool?
        let recorder = Recorder(library: library) { _ in
            playedIntoTheRecording = MainActor.assumeIsolated { output.isPlaying }
            throw CocoaError(.featureUnsupported)
        }
        let player = player(recorder)
        player.toggle(lines()[0], of: item.id, in: item.folder)
        XCTAssertTrue(output.isPlaying)
        Task { await recorder.toggle() }
        while playedIntoTheRecording == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertEqual(playedIntoTheRecording, false, "silent before the microphone opens")
        XCTAssertNil(player.playing)

        let running = DesignSnapshots.recording(in: library)
        let blocked = self.player(running)
        blocked.toggle(lines()[0], of: item.id, in: item.folder)
        XCTAssertEqual(output.clips.count, 1)
        XCTAssertNil(blocked.playing)
        running.stop()
        blocked.toggle(lines()[0], of: item.id, in: item.folder)
        XCTAssertEqual(output.clips.count, 2)
    }

    func testDeletingTheAudioOrTheMeetingStopsIt() throws {
        let player = player(), lines = lines()
        player.toggle(lines[0], of: item.id, in: item.folder)
        library.deleteAudio([library.items[1]])
        library.rename(item, to: "別の題名")
        XCTAssertNotNil(player.playing, "what happens to other things does not stop it")
        library.deleteAudio([item])
        XCTAssertFalse(output.isPlaying)
        XCTAssertNil(player.playing)
        XCTAssertNil(MeetingSound(of: library.items[0], player: player), "and there is no button any more")

        try Data(count: 1000).write(to: item.folder.appendingPathComponent(MeetingStore.systemFileName))
        library.refresh()
        player.toggle(lines[0], of: item.id, in: item.folder)
        XCTAssertTrue(output.isPlaying)
        library.delete([item])
        XCTAssertFalse(output.isPlaying)
    }

    func testABubbleThatIsGoneStopsAndOneThatStaysGoesOn() throws {
        let player = player(), lines = lines()
        let sound = try XCTUnwrap(MeetingSound(of: item, player: player))
        sound.toggle(lines[1])
        sound.keep(lines)
        XCTAssertNotNil(player.playing)
        sound.keep([lines[0]])
        XCTAssertNil(player.playing)
    }

    func testABubbleThatCannotBePlayedSaysSoUntilTheNextPress() throws {
        let player = player(), lines = lines()
        output.error = CocoaError(.fileReadCorruptFile)
        player.toggle(lines[0], of: item.id, in: item.folder)
        XCTAssertNil(player.playing)
        XCTAssertEqual(player.failed?.line, lines[0].id)
        output.error = nil
        player.toggle(lines[1], of: item.id, in: item.folder)
        XCTAssertNil(player.failed)
        XCTAssertNotNil(player.playing)
    }

    /// Renders into memory instead of the speakers.
    func testTheMacPlaysExactlyTheFramesOfTheClip() throws {
        let file = root.appendingPathComponent("ramp.caf"), rate = 16_000.0
        // Every frame has a value of its own.
        let ramp = (0..<Int(3 * rate)).map { Float($0) / 65_536 }
        let caf = try createMonoCAF(url: file, sampleRate: rate)
        writeMono(caf, ramp)
        ExtAudioFileDispose(caf)
        let folder = root.appendingPathComponent("one")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: file, to: folder.appendingPathComponent(MeetingStore.systemFileName))
        let line = JoinedSegments.join([TranscriptSegment(speaker: .other, start: 1, end: 1.5, text: "はい")], cues: [])[0]
        let clip = try XCTUnwrap(VoiceClip(of: line, in: folder))

        let engine = AVAudioEngine()
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1))
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
        let node = try SpeakerOutput.schedule(clip, on: engine) {}
        try engine.start()
        node.play()
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096))
        var heard: [Float] = []
        while heard.count < ramp.count {
            guard try engine.renderOffline(4096, to: buffer) == .success else { break }
            heard += UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))
        }
        engine.stop()
        let sound = heard.filter { $0 > 0 }
        XCTAssertEqual(sound.count, Int(1.3 * rate))
        XCTAssertEqual(Double(try XCTUnwrap(sound.first)) * 65_536, 0.5 * rate, accuracy: 2)
        XCTAssertEqual(Double(try XCTUnwrap(sound.last)) * 65_536, 1.8 * rate - 1, accuracy: 2)
    }
}
