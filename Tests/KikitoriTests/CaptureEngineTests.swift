import AVFoundation
import XCTest
@testable import Kikitori
@testable import MeetingCore

/// Pulls out and swaps devices that exist only here. The clock is theirs, so nothing waits.
final class CaptureEngineTests: XCTestCase {
    private typealias Mic = FakeCaptureDevices.Mic
    private var folder: URL!
    private let headset = Mic(name: "headset", level: 0.3)

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-capture-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    /// Records while `meeting` changes the devices, and returns the tracks.
    private func record(_ devices: FakeCaptureDevices, line: UInt = #line, _ meeting: (CaptureEngine) -> Void) throws -> (mic: Heard, system: Heard) {
        let engine = try CaptureEngine(folder: folder, devices: devices, now: { devices.time })
        let pipeline = try EchoCancelPipeline(captureRate: engine.sampleRate, outputURL: folder.appendingPathComponent(MeetingStore.micEchoCancelledFileName),
                                              onAudio: { _ in })
        pipeline.start()
        let start = devices.time
        try engine.start(pipeline: pipeline, keepsTime: false)
        meeting(engine)
        engine.stop()
        pipeline.finish()
        XCTAssertEqual(devices.openRigs, 0, "every device is closed", line: line)
        let tracks = try [MeetingStore.micFileName, MeetingStore.systemFileName, MeetingStore.micEchoCancelledFileName].map {
            try Heard(readMonoTrack(folder.appendingPathComponent($0)))
        }
        // Silence is written half a second late.
        for track in tracks { XCTAssertEqual(track.seconds, devices.time - start, accuracy: 0.7, line: line) }
        XCTAssertEqual(tracks[0].seconds, tracks[1].seconds, accuracy: 0.001, line: line)
        return (tracks[0], tracks[1])
    }

    private struct Heard {
        let samples: [Float], rate: Double
        init(_ track: (samples: [Float], rate: Double)) { (samples, rate) = track }

        var seconds: Double { Double(samples.count) / rate }
        /// How long the track has this level, and from when to when.
        func has(_ level: Float) -> (seconds: Double, from: Double, to: Double) {
            let found = samples.indices.filter { abs(samples[$0] - level) < 0.01 }
            return (Double(found.count) / rate, Double(found.first ?? 0) / rate, Double(found.last ?? 0) / rate)
        }
    }

    func testAnotherMicrophoneAtAnotherRateTakesOverWithoutAGap() throws {
        let devices = FakeCaptureDevices(mic: headset)
        let tracks = try record(devices) { engine in
            devices.run(engine, 3)
            devices.others = [headset]
            devices.mic = Mic(name: "built-in", rate: 16_000, level: 0.6)
            devices.run(engine, 4)
            XCTAssertEqual(engine.status?.micName, "built-in")
        }
        let (old, new) = (tracks.mic.has(0.3), tracks.mic.has(0.6))
        XCTAssertLessThan(old.to, 4.5)
        XCTAssertEqual(old.seconds + new.seconds, 7, accuracy: 0.05)
        XCTAssertEqual(tracks.system.has(0.2).seconds, 7, accuracy: 0.05)
        XCTAssertEqual(tracks.mic.rate, 48_000)
    }

    func testWithoutAnyMicrophoneTheOtherSideGoesOnAndTheMicrophoneComesBackByItself() throws {
        let devices = FakeCaptureDevices(mic: headset)
        let tracks = try record(devices) { engine in
            devices.run(engine, 3)
            devices.mic = nil
            devices.run(engine, 5)
            XCTAssertNil(engine.status?.mic)
            XCTAssertNotNil(engine.status?.system)
            devices.mic = Mic(name: "headset", level: 0.6)
            devices.run(engine, 4)
            XCTAssertNotNil(engine.status?.mic)
        }
        XCTAssertEqual(tracks.mic.has(0.3).to, 3, accuracy: 0.02)
        XCTAssertEqual(tracks.mic.has(0.6).from, 8.5, accuracy: 0.7)
        XCTAssertGreaterThan(tracks.system.has(0.2).seconds, 11)
        XCTAssertEqual(tracks.system.has(0.2).to, 12, accuracy: 0.02)
    }

    func testAMicrophoneThatGoesSilentWithoutLeavingDoesNotTakeTheOtherSideWithIt() throws {
        let devices = FakeCaptureDevices(mic: headset)
        let tracks = try record(devices) { engine in
            devices.run(engine, 3)
            devices.mic?.gives = false
            devices.run(engine, 12)
            XCTAssertNil(engine.status?.mic)
            devices.mic?.gives = true
            devices.run(engine, 15)
            XCTAssertNotNil(engine.status?.mic)
        }
        XCTAssertGreaterThan(tracks.system.has(0.2).seconds, 20)
        XCTAssertEqual(tracks.mic.has(0.3).to, 30, accuracy: 0.02)
    }

    func testWhenTheOtherAppsCannotBeRecordedTheMicrophoneIs() throws {
        let devices = FakeCaptureDevices(mic: headset, system: nil)
        let tracks = try record(devices) { engine in
            devices.run(engine, 3)
            XCTAssertNil(engine.status?.system)
            devices.system = 0.2
            devices.run(engine, 15)
            XCTAssertNotNil(engine.status?.system)
        }
        XCTAssertEqual(tracks.mic.has(0.3).seconds, 18, accuracy: 0.05)
        XCTAssertEqual(tracks.system.has(0.2).to, 18, accuracy: 0.02)
    }

    func testTimeGoesOnWhileThereIsNothingToRecordFrom() throws {
        let devices = FakeCaptureDevices(mic: headset)
        let tracks = try record(devices) { engine in
            devices.run(engine, 2)
            (devices.mic, devices.system) = (nil, nil)
            devices.run(engine, 20)
            XCTAssertGreaterThan(engine.status!.at - engine.status!.lastSound, 19)
            (devices.mic, devices.system) = (Mic(name: "new", level: 0.6), 0.2)
            devices.run(engine, 5)
        }
        XCTAssertEqual(tracks.mic.has(0.3).to, 2, accuracy: 0.02)
        XCTAssertGreaterThan(tracks.mic.has(0.6).from, 22)
        XCTAssertLessThan(tracks.mic.has(0.6).from, 24.5)
        XCTAssertEqual(tracks.mic.has(0.6).to, 27, accuracy: 0.02)
    }

    /// A wireless headset lowers the rate of its speaker as soon as its microphone is used.
    func testAnOutputThatChangesItsRateLeavesNoGap() throws {
        let devices = FakeCaptureDevices(mic: headset)
        let tracks = try record(devices) { engine in
            for rate in [24_000.0, 48_000, 16_000] {
                devices.run(engine, 2)
                devices.outputRate = rate
            }
            devices.run(engine, 2)
        }
        XCTAssertEqual(tracks.mic.has(0.3).seconds, 8, accuracy: 0.05)
        XCTAssertEqual(tracks.system.has(0.2).seconds, 8, accuracy: 0.05)
    }

    func testADeviceThatNeverAnswersDoesNotKeepTheSoundFromBeingSaved() throws {
        let devices = FakeCaptureDevices(mic: headset)
        let engine = try CaptureEngine(folder: folder, devices: devices, now: { devices.time })
        let pipeline = try EchoCancelPipeline(captureRate: engine.sampleRate, outputURL: folder.appendingPathComponent("x.caf"), onAudio: { _ in })
        try engine.start(pipeline: pipeline, keepsTime: false)
        devices.run(engine, 2)
        let answer = DispatchSemaphore(value: 0)
        devices.stuck = answer
        engine.stop()
        XCTAssertEqual(try Heard(readMonoTrack(folder.appendingPathComponent(MeetingStore.micFileName))).has(0.3).seconds, 2, accuracy: 0.02)
        answer.signal()
        pipeline.finish()
    }

    func testWithoutAnyDeviceTheReasonIsTheMicrophone() {
        XCTAssertThrowsError(try CaptureEngine(folder: folder, devices: FakeCaptureDevices(mic: nil, system: nil))) {
            XCTAssertEqual(Notice.reason($0), "マイクが見つかりません。")
        }
    }
}
