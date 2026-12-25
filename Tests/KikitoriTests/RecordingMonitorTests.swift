import SpeakerCues
import SwiftUI
import XCTest
@testable import Kikitori
@testable import MeetingCore

/// Devices that say what a test wants, and record nothing.
private final class SayingSource: AudioSource, @unchecked Sendable {
    let sampleRate = 48_000.0, micName = "headset", systemName = "s"
    let micMeter = LevelMeter(), systemMeter = LevelMeter()
    private let lock = NSLock()
    private var said = CaptureStatus(micName: "headset", mic: .init(), system: .init())
    var status: CaptureStatus? { lock.withLock { said } }

    func say(_ change: (inout CaptureStatus) -> Void) { lock.withLock { change(&said) } }
    func start(pipeline: EchoCancelPipeline) {}
    func stop() {}
}

private final class Disk: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes: Int64
    init(minutes: Double) { bytes = Self.bytes(minutes) }
    var free: Int64 { lock.withLock { bytes } }
    func leave(minutes: Double) { lock.withLock { bytes = Self.bytes(minutes) } }
    private static func bytes(_ minutes: Double) -> Int64 { DiskSpace.reserve + Int64(minutes * 60 * (48_000 * 4 + 32_000)) }
}

@MainActor
final class RecordingMonitorTests: XCTestCase {
    private var root: URL!
    private var library: MeetingLibrary!
    private var recorder: Recorder!
    private var source: SayingSource!
    private var disk: Disk!
    private var alerted: [Notice] = []

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-monitor-\(UUID().uuidString)")
        library = MeetingLibrary(root: root.appendingPathComponent("meetings"), folderStore: MeetingFolderStore(directory: root),
                                 makeTranscriber: { .failure(.missingModel) })
        (source, disk) = (SayingSource(), Disk(minutes: 600))
        var surroundings = RecordingSurroundings(freeSpace: { [disk = disk!] _ in disk.free }, isMicMuted: { false }, isAnotherAppPlaying: { false },
                                                 isSystemAllowed: { true })
        surroundings.alert = { [weak self] _, new in self?.alerted += new }
        (surroundings.pause, surroundings.longPause) = (.milliseconds(5), .milliseconds(5))
        recorder = Recorder(library: library, source: { [source = source!] _ in source }, surroundings: surroundings)
    }

    override func tearDown() async throws {
        recorder.stop()
        try? FileManager.default.removeItem(at: root)
    }

    private func wait(_ what: String, until isTrue: () -> Bool) async throws {
        for _ in 0..<1000 {
            if isTrue() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail(what)
    }

    private var failure: Notice? { if case .failed(let notice) = recorder.phase { notice } else { nil } }

    func testAMissingMicrophoneIsShownOnceAndGoesWhenItIsBack() async throws {
        await recorder.toggle()
        source.say { ($0.mic, $0.micName) = (nil, nil) }
        try await wait("the page says it") { self.recorder.problems == [.recording(.noMic)] }
        source.say { ($0.at, $0.lastSound) = (5, 5) }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(alerted, [.recording(.noMic)])
        XCTAssertNotNil(recorder.recording, "it goes on")
        source.say { ($0.mic, $0.micName) = (.init(), "headset") }
        try await wait("it goes away") { self.recorder.problems.isEmpty }
    }

    func testAnotherMicrophoneIsNamedOnThePageOnly() async throws {
        await recorder.toggle()
        source.say { $0.micName = "built-in" }
        try await wait("the page says it") { self.recorder.problems == [.microphoneChanged(to: "built-in")] }
        XCTAssertEqual(alerted, [])
    }

    func testFilesThatDoNotGrowAreNoticed() async throws {
        await recorder.toggle()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(recorder.problems, [])
        source.say { $0.at = 20; $0.lastSound = 20 }
        try await wait("the page says it") { self.recorder.problems == [.recording(.notWriting)] }
    }

    func testARecordingDoesNotStartWithoutSpace() async throws {
        disk.leave(minutes: 1)
        await recorder.toggle()
        XCTAssertEqual(failure, .noSpaceToStart)
        library.refresh()
        XCTAssertEqual(library.items.count, 0)
        disk.leave(minutes: 600)
        await recorder.toggle()
        XCTAssertNotNil(recorder.recording)
    }

    func testARecordingWarnsBeforeTheDiskIsFullAndThenSavesWhatThereIs() async throws {
        await recorder.toggle()
        let id = try XCTUnwrap(recorder.recording?.id)
        disk.leave(minutes: 25)
        try await wait("a warning") { self.recorder.problems == [.recording(.spaceLow(minutes: 30))] }
        XCTAssertNotNil(recorder.recording)
        disk.leave(minutes: 0)
        try await wait("a stop") { self.recorder.isIdle }
        XCTAssertEqual(failure, .stoppedForSpace)
        XCTAssertEqual(alerted, [.recording(.spaceLow(minutes: 30)), .stoppedForSpace])
        XCTAssertEqual(recorder.problems, [])
        let item = try XCTUnwrap(library.items.first { $0.id == id })
        XCTAssertNotNil(item.record.endedAt)
        XCTAssertEqual(item.record.state, .done)
        XCTAssertNoThrow(try readMonoTrack(item.folder.appendingPathComponent(MeetingStore.micEchoCancelledFileName)))
    }

    func testSomeoneWhoSpeaksIntoSilenceIsNoticedAndAnEmptyCallIsNot() async throws {
        for (cue, expected) in [(SpeakerCue.Source.ax, [Notice.recording(.systemLost)]), (.oneOnOne, [])] {
            source.say { $0.system = .init(silentSince: 0) }
            var shown: [Notice] = []
            let monitor = RecordingMonitor(source: source, folder: root, surroundings: recorderSurroundings,
                                           call: .init(cues: { ([SpeakerCue(start: 1, end: .infinity, who: .person("名前A"), confidence: 1, source: cue)], 20) }),
                                           changed: { all, _ in shown = all }, spaceRanOut: {})
            try await Task.sleep(for: .milliseconds(100))
            monitor.stop()
            XCTAssertEqual(shown, expected)
        }
    }

    private var recorderSurroundings: RecordingSurroundings {
        RecordingSurroundings(freeSpace: { _ in nil }, isMicMuted: { false }, isAnotherAppPlaying: { true }, isSystemAllowed: { true },
                              pause: .milliseconds(5), longPause: .milliseconds(5))
    }

    /// Runs only when asked: `KIKITORI_SNAPSHOT_DIR=/tmp/kikitori-snapshots swift test --filter RecordingMonitorTests`
    func testRenderNotices() throws {
        guard let path = ProcessInfo.processInfo.environment["KIKITORI_SNAPSHOT_DIR"] else {
            throw XCTSkip("set KIKITORI_SNAPSHOT_DIR to render the notices")
        }
        let output = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let segments = [TranscriptSegment(speaker: .other, start: 5, end: 9, text: "まず先週の進捗について共有させてください。"),
                        TranscriptSegment(speaker: .me, start: 10, end: 12, text: "お願いします。")]
        func page(_ notices: [Notice]) -> AnyView {
            AnyView(RecordingScreen(title: "リリース準備の打ち合わせ", stage: .listening(since: Date().addingTimeInterval(-756)), segments: segments,
                                    notices: notices, meLevel: { 0 }, otherLevel: { 0.8 }, rename: { _ in }, stop: {}))
        }
        func alert(_ notices: [Notice]) -> AnyView { AnyView(RecordingAlertView(notices: notices, dismiss: { _ in }, open: {}).padding(Space.xl)) }
        let every: [RecordingProblem] = [.noSound, .noMic, .noSystem, .systemNotAllowed, .micSilent, .systemLost, .systemSilent, .notWriting, .spaceLow(minutes: 120)]
        let all = VStack(spacing: Space.s) {
            ForEach(every.map(Notice.recording) + [.microphoneChanged(to: "Sample Mic"), .stoppedForSpace, .noSpaceToStart]) { NoticeBanner(notice: $0) }
        }.column()
        let views: [(String, AnyView, CGSize)] = [
            ("recording-no-mic", page([.recording(.noMic)]), CGSize(width: 1000, height: 680)),
            ("recording-space-low", page([.recording(.spaceLow(minutes: 30))]), CGSize(width: 1000, height: 680)),
            ("recording-alert", alert([.recording(.noMic)]), CGSize(width: 430, height: 210)),
            ("recording-alert-two", alert([.recording(.noMic), .recording(.spaceLow(minutes: 10))]), CGSize(width: 430, height: 290)),
            ("recording-notices", AnyView(all), CGSize(width: 760, height: 960)),
        ]
        let renders = views.flatMap { view in [false, true].map { (view.0 + ($0 ? "-dark" : "-light"), DesignSnapshots.host(view.1, size: view.2, dark: $0)) } }
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        for (name, window) in renders { try DesignSnapshots.draw(window, to: output.appendingPathComponent("\(name).png")) }
    }
}
