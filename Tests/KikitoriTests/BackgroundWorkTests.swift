import AVFoundation
import Combine
import SwiftUI
import XCTest
@testable import Kikitori

/// Plays made-up speech into a recording, ten times as fast as people talk.
private final class FastSource: AudioSource {
    static let seconds = 40.0
    let sampleRate = 48_000.0
    let micName = "test mic", systemName = "test system"
    let micMeter = LevelMeter(), systemMeter = LevelMeter()
    private let folder: URL
    private let queue = DispatchQueue(label: "test.source")
    private var timer: DispatchSourceTimer?
    private var pushed = 0
    private(set) var isDone = false

    /// The two tracks are different noises. Each second ends with a pause of 0.3 s.
    private static func track(_ seed: UInt64) -> [Float] {
        var state = seed
        return (0..<Int(48_000 * seconds)).map { index in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let noise = Float(Int32(truncatingIfNeeded: state >> 32)) / Float(Int32.max)
            return noise * (index % 48_000 < 33_600 ? 0.2 : 0.0005)
        }
    }
    private static let tracks = (mic: track(1), system: track(2))

    init(folder: URL) { self.folder = folder }

    func start(pipeline: EchoCancelPipeline) throws {
        for (name, samples) in [(MeetingStore.micFileName, Self.tracks.mic), (MeetingStore.systemFileName, Self.tracks.system)] {
            let file = try createMonoCAF(url: folder.appendingPathComponent(name), sampleRate: sampleRate)
            writeMono(file, samples)
            ExtAudioFileDispose(file)
        }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(20))
        timer.setEventHandler { [self] in
            let range = pushed..<min(pushed + 9600, Self.tracks.mic.count)
            guard !range.isEmpty else { isDone = true; return }
            Self.tracks.mic[range].withUnsafeBufferPointer { mic in
                Self.tracks.system[range].withUnsafeBufferPointer { system in
                    pipeline.push(mic: mic.baseAddress!, system: system.baseAddress!, frames: range.count)
                }
            }
            pushed = range.upperBound
        }
        timer.resume()
        self.timer = timer
    }

    func stop() { timer?.cancel(); queue.sync {} }
}

/// Answers live chunks at once, and holds the chunks of a final pass until told to go on.
private final class HeldTranscriber: Transcriber, @unchecked Sendable {
    let model = "held"
    private let lock = NSLock()
    private var isOpen = false
    private var passes = 0

    /// How many final passes have begun.
    var begun: Int { lock.withLock { passes } }
    func letFinalPassesThrough() { lock.withLock { isOpen = true } }
    func hold() { lock.withLock { isOpen = false } }

    func prepare() async throws {
        lock.withLock { passes += 1 }
        while !lock.withLock({ isOpen }) { try await Task.sleep(for: .milliseconds(5)) }
    }

    func transcribe(_ chunk: AudioChunk, wordTimes: Bool) async throws -> WhisperResult {
        let text = "\(chunk.speaker.rawValue) \(Int(chunk.start.rounded()))"
        return WhisperResult(segments: [WhisperSegment(start: 0, end: chunk.duration, text: text, noSpeechProb: 0, avgLogprob: 0, compressionRatio: 1)])
    }
}

/// Counts the chunks sent, and how many were on their way at once.
private final class CountingTranscriber: Transcriber, @unchecked Sendable {
    let model = "counting"
    private let lock = NSLock()
    private var counts = (sent: 0, now: 0, most: 0)

    var sent: Int { lock.withLock { counts.sent } }
    var mostAtOnce: Int { lock.withLock { counts.most } }

    func prepare() async throws {}

    func transcribe(_ chunk: AudioChunk, wordTimes: Bool) async throws -> WhisperResult {
        lock.withLock { counts.sent += 1; counts.now += 1; counts.most = max(counts.most, counts.now) }
        try await Task.sleep(for: .milliseconds(100))
        lock.withLock { counts.now -= 1 }
        return WhisperResult(segments: [])
    }
}

private struct FailingTranscriber: Transcriber {
    let model = "failing"
    func prepare() async throws { throw TranscriptionError.http(status: 503, body: "") }
    func transcribe(_ chunk: AudioChunk, wordTimes: Bool) async throws -> WhisperResult { throw TranscriptionError.http(status: 503, body: "") }
}

/// Recordings and final passes go on whatever the window shows, and survive a quit.
@MainActor
final class BackgroundWorkTests: XCTestCase {
    private var root: URL!
    private var transcriber: HeldTranscriber!
    private var library: MeetingLibrary!
    private var recorder: Recorder!
    private var source: FastSource?
    private var past: [String] = []

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-work-\(UUID().uuidString)")
        past = try DesignSnapshots.sampleLibrary(in: root).1
        transcriber = HeldTranscriber()
        library = launch()
        recorder = Recorder(library: library) { [unowned self] folder in
            let source = FastSource(folder: folder)
            self.source = source
            return source
        }
    }

    override func tearDown() async throws {
        library.prepareToQuit()
        try? FileManager.default.removeItem(at: root)
    }

    /// The library of a new launch over the same files.
    private func launch(_ transcriber: Transcriber? = nil) -> MeetingLibrary {
        let transcriber = transcriber ?? self.transcriber!
        let library = MeetingLibrary(root: root.appendingPathComponent("meetings"), folderStore: MeetingFolderStore(directory: root),
                                     makeTranscriber: { .success(transcriber) })
        library.markInterruptedMeetings()
        library.resumeFinalPasses()
        return library
    }

    private func item(_ id: String, in library: MeetingLibrary? = nil) throws -> MeetingLibrary.Item {
        try XCTUnwrap((library ?? self.library).items.first { $0.id == id })
    }

    private func stage(_ id: String, in library: MeetingLibrary? = nil) throws -> MeetingLibrary.Stage? {
        try (library ?? self.library).stage(of: item(id, in: library))
    }

    private func wait(_ what: String, until isTrue: () throws -> Bool) async throws {
        for _ in 0..<1000 {
            if try isTrue() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("timed out waiting for \(what)")
    }

    private func record() async throws -> String {
        await recorder.toggle()
        return try XCTUnwrap(recorder.recording?.id)
    }

    /// Two past meetings with audio to transcribe.
    private func addAudio(to ids: [String]) throws {
        for id in ids {
            for name in MeetingStore.audioFileNames {
                let file = try createMonoCAF(url: item(id).folder.appendingPathComponent(name), sampleRate: 16_000)
                writeMono(file, (0..<48_000).map { sin(Float($0) * 0.2) * ($0 % 16_000 < 12_000 ? 0.3 : 0.0002) })
                ExtAudioFileDispose(file)
            }
        }
        library.refresh()
    }

    func testMovingThroughThePagesLosesNoSoundAndNoLiveText() async throws {
        let id = try await record()
        let window = NSWindow(contentRect: CGRect(x: -20000, y: -20000, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.orderOut(nil) }
        let guide = SetupGuide(access: FakeSetupAccess(.done, .done, .done))
        func show(_ opened: String?) {
            window.contentView = NSHostingView(rootView: MainView(recorder: recorder, library: library, guide: guide, selection: MeetingSelection(opened: opened)).id(UUID()))
        }
        window.orderFrontRegardless()
        var renamed = false
        while source?.isDone == false {
            for page in [id, nil, past[0], past[1]] {
                show(page)
                try await Task.sleep(for: .milliseconds(120))
            }
            if !renamed {
                library.rename(try item(past[1]), to: "録音中に直した題名")
                library.rename(try item(id), to: "いま録っている会議")
                renamed = true
            }
        }
        guard case .recording(let session) = recorder.phase, let live = session.live else { return XCTFail("the recording ended by itself") }
        // 40 s of speech on each side, in chunks of 12 to 20 s.
        try await wait("the live text") { live.segments.filter { $0.end > 24 }.count >= 2 }
        for speaker in [Speaker.me, .other] {
            let lines = live.segments.filter { $0.speaker == speaker }.sorted { $0.start < $1.start }
            XCTAssertEqual(lines.first?.start, 0)
            for (line, next) in zip(lines, lines.dropFirst()) { XCTAssertEqual(line.end, next.start, accuracy: 0.001, "no gap in \(speaker)") }
        }
        recorder.stop()
        let track = try AVAudioFile(forReading: item(id).folder.appendingPathComponent(MeetingStore.micEchoCancelledFileName))
        XCTAssertEqual(Double(track.length) / 16_000, FastSource.seconds, accuracy: 0.05)
        XCTAssertEqual(try item(past[1]).record.title, "録音中に直した題名")
        XCTAssertEqual(try item(id).record.title, "いま録っている会議")
        XCTAssertNotNil(library.transcript(of: try item(id)), "the live text shows until the final pass ends")
    }

    func testTheNextMeetingRecordsWhileTheLastOneIsTranscribedAndThePassesTakeTurns() async throws {
        let first = try await record()
        XCTAssertEqual(try stage(first), .recording)
        XCTAssertEqual(library.deletionBlock([try item(first)]), "録音中の会議は削除できません")
        await recorder.toggle()
        XCTAssertTrue(recorder.isIdle, "stopping does not wait for the final pass")
        try await wait("the first pass") { transcriber.begun == 1 }

        let second = try await record()
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(try stage(first), .transcribing(done: 0, total: 0))
        XCTAssertEqual(try stage(second), .recording)
        recorder.stop()
        XCTAssertEqual(try stage(second), .waiting)
        XCTAssertEqual(library.deletionBlock([try item(second)]), "清書を待っている会議は削除できません")
        library.delete([try item(first), try item(second)])
        library.deleteAudio([try item(second)])
        library.retranscribe(try item(second))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(transcriber.begun, 1, "one pass at a time")
        XCTAssertNotNil(try item(second).audioSize)

        transcriber.letFinalPassesThrough()
        await library.finalPassEnded(first)
        XCTAssertNotNil(library.activity[second])
        await library.finalPassEnded(second)
        XCTAssertEqual(transcriber.begun, 2)
        for id in [first, second] {
            XCTAssertEqual(try item(id).record.state, .done)
            XCTAssertNil(try stage(id))
        }
    }

    func testAPassCutShortByAQuitAndTheOnesInLineGoOnAtTheNextLaunch() async throws {
        try addAudio(to: [past[0], past[1]])
        let before = library.transcript(of: try item(past[0]))
        library.retranscribe(try item(past[0]))
        library.retranscribe(try item(past[1]))
        let recorded = try await record()
        try await wait("some sound") { source?.isDone == true }
        // Quitting, as the app delegate does it.
        recorder.stop()
        library.prepareToQuit()
        try await Task.sleep(for: .milliseconds(100))
        for id in [past[0], past[1], recorded] { XCTAssertEqual(try MeetingStore.readRecord(in: item(id).folder).state, .interrupted) }
        XCTAssertEqual(MeetingStore.readTranscript(in: try item(past[0]).folder), before, "the old text stays until there is a new one")

        transcriber.letFinalPassesThrough()
        let next = launch()
        XCTAssertEqual(try stage(past[1], in: next), .waiting)
        for id in [past[0], past[1], recorded] {
            await next.finalPassEnded(id)
            XCTAssertEqual(try item(id, in: next).record.state, .done)
            XCTAssertEqual(next.transcript(of: try item(id, in: next))?.model, "held")
        }
        XCTAssertTrue(launch().activity.isEmpty, "nothing is left for the launch after that")
    }

    func testAfterACrashTheOnesInLineGoOnButThePassThatRanWaitsForTheUser() async throws {
        try addAudio(to: [past[0], past[1]])
        library.retranscribe(try item(past[0]))
        library.retranscribe(try item(past[1]))
        try await wait("the first pass") { transcriber.begun == 1 }
        // No goodbye. The old library keeps waiting for its transcriber and writes nothing more.
        let other = HeldTranscriber()
        other.letFinalPassesThrough()
        let next = launch(other)
        XCTAssertEqual(try stage(past[0], in: next), .interrupted)
        await next.finalPassEnded(past[1])
        XCTAssertNil(try stage(past[1], in: next))
        next.retranscribe(try item(past[0], in: next))
        await next.finalPassEnded(past[0])
        XCTAssertNil(try stage(past[0], in: next))
    }

    func testAFailedPassSaysSoKeepsTheOldTextAndCanBeTriedAgain() async throws {
        try addAudio(to: [past[0]])
        let failing = launch(FailingTranscriber())
        let before = failing.transcript(of: try item(past[0], in: failing))
        failing.retranscribe(try item(past[0], in: failing))
        await failing.finalPassEnded(past[0])
        XCTAssertEqual(try stage(past[0], in: failing), .failed)
        XCTAssertEqual(failing.messages[past[0]]?.action, .retranscribe)
        XCTAssertEqual(failing.transcript(of: try item(past[0], in: failing)), before)
        XCTAssertNil(failing.deletionBlock([try item(past[0], in: failing)]))
    }

    func testAnUpdateSeesNoPauseBetweenARecordingAndItsFinalPass() async throws {
        var states: [Bool] = []
        let watch = Updates.work(of: recorder, and: library).sink { states.append($0) }
        defer { watch.cancel() }
        let id = try await record()
        recorder.stop()
        transcriber.letFinalPassesThrough()
        await library.finalPassEnded(id)
        XCTAssertEqual(states, [false, true, false])
    }

    func testAFinalPassSendsNothingWhileLiveTextIsAwaitedAndOneChunkAtATimeWhileRecording() async throws {
        try addAudio(to: [past[0]])
        let folder = try item(past[0]).folder
        for (isRecording, atOnce) in [(true, 1), (false, 2)] {
            let liveFirst = LiveFirst()
            liveFirst.isRecording = isRecording
            let counting = CountingTranscriber()
            let (awaited, live) = AsyncStream<Void>.makeStream()
            let liveChunk = Task { await liveFirst.live { for await _ in awaited {} } }
            await Task.yield()
            let pass = Task { try await FinalTranscription.run(folder: folder, meetingId: past[0], transcriber: counting,
                                                               separateVoices: nil, liveFirst: liveFirst, progress: { _ in }) }
            // Long enough to send every chunk of these three seconds, were nothing in the way.
            try await Task.sleep(for: .milliseconds(700))
            XCTAssertEqual(counting.sent, 0)
            live.finish()
            await liveChunk.value
            let transcript = try await pass.value
            XCTAssertEqual(transcript.missing.count, 0)
            XCTAssertGreaterThan(counting.sent, 1)
            XCTAssertEqual(counting.mostAtOnce, atOnce)
        }
    }
}
