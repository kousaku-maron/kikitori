import XCTest
@testable import MeetingCore

final class RecordingHealthTests: XCTestCase {
    private typealias Track = RecordingHealth.Track
    private let heard = Track(silentSince: nil, wasHeard: true)

    /// What is wrong at `at` when the sound arrives and the devices give these tracks.
    private func problems(at: Double = 1000, mic: Track?, system: Track?, _ change: (inout RecordingHealth.Reading) -> Void = { _ in }) -> [RecordingProblem] {
        var reading = RecordingHealth.Reading(at: at, lastSound: at, mic: mic, system: system)
        change(&reading)
        var health = RecordingHealth()
        return health.look(reading)
    }

    func testAMeetingWithSoundHasNoProblem() {
        XCTAssertEqual(problems(mic: heard, system: heard), [])
    }

    func testAMissingSideIsAProblemAtOnce() {
        XCTAssertEqual(problems(mic: nil, system: heard), [.noMic])
        XCTAssertEqual(problems(mic: heard, system: nil), [.noSystem])
    }

    func testNoSoundAtAllIsOneProblemAndNotThree() {
        XCTAssertEqual(problems(mic: nil, system: nil) { $0.lastSound = $0.at - 4 }, [.noSound])
        XCTAssertEqual(problems(mic: heard, system: heard) { $0.lastSound = $0.at - 2 }, [], "new devices take a moment")
    }

    func testAMicrophoneOfZerosIsAProblemUnlessTheUserIsMuted() {
        let dead = Track(silentSince: 900)
        XCTAssertEqual(problems(mic: dead, system: heard), [.micSilent])
        XCTAssertEqual(problems(mic: dead, system: heard) { $0.isMicMuted = true }, [])
        XCTAssertEqual(problems(at: 950, mic: dead, system: heard), [])
        XCTAssertEqual(problems(mic: Track(silentSince: 900, wasHeard: true), system: heard), [], "a headset has a mute button of its own")
    }

    func testAQuietMeetingIsNoProblem() {
        XCTAssertEqual(problems(mic: heard, system: Track(silentSince: 100, wasHeard: true)) { $0.isAnotherAppPlaying = true }, [])
        XCTAssertEqual(problems(mic: heard, system: Track(silentSince: 0)), [], "no other app plays anything")
        XCTAssertEqual(problems(at: 200, mic: heard, system: Track(silentSince: 0)) { $0.isAnotherAppPlaying = true }, [])
    }

    func testSilenceOfTheOtherSideIsCertainOnlyWithAReason() {
        let silent = Track(silentSince: 0)
        XCTAssertEqual(problems(at: 1, mic: heard, system: silent) { $0.isSystemAllowed = false }, [.systemNotAllowed])
        XCTAssertEqual(problems(mic: heard, system: heard) { $0.isSystemAllowed = false }, [], "it is recorded, whatever macOS says")
        XCTAssertEqual(problems(at: 30, mic: heard, system: silent) { $0.othersSpoke = 6 }, [.systemLost])
        XCTAssertEqual(problems(mic: heard, system: silent) { $0.isAnotherAppPlaying = true }, [.systemSilent])
        XCTAssertFalse(RecordingProblem.systemSilent.isCertain)
    }

    func testAFileThatStopsGrowingIsAProblemUntilItGrowsAgain() {
        var health = RecordingHealth()
        func look(_ at: Double, _ sizes: [Int64]) -> [RecordingProblem] {
            var reading = RecordingHealth.Reading(at: at, lastSound: at, mic: heard, system: heard)
            reading.fileSizes = sizes
            return health.look(reading)
        }
        XCTAssertEqual(look(5, [10, 10, 10]), [])
        XCTAssertEqual(look(10, [20, 20, 20]), [])
        XCTAssertEqual(look(20, [30, 20, 30]), [])
        XCTAssertEqual(look(25, [40, 20, 40]), [.notWriting])
        XCTAssertEqual(look(30, [50, 30, 50]), [])
        XCTAssertEqual(look(90, [60, 40, 60]), [], "nobody looked for a minute")
    }

    func testSpaceIsCountedInMinutesOfRecording() {
        let hour = Int64((48_000 * 4 + 32_000) * 3600)
        XCTAssertEqual(DiskSpace.minutes(free: DiskSpace.reserve + hour, sampleRate: 48_000), 60, accuracy: 0.01)
        XCTAssertTrue(DiskSpace.canStart(free: DiskSpace.reserve + hour))
        XCTAssertFalse(DiskSpace.canStart(free: DiskSpace.reserve))
    }

    func testSpaceWarnsEarlyThenMoreUrgentlyAndDoesNotFlicker() {
        var space = DiskSpace()
        XCTAssertEqual([500, 119, 121, 100, 29, 31, 9, 11, 500].map { space.warning(minutes: $0) }, [nil, 120, 120, 120, 30, 30, 10, 10, nil])
    }

    func testEachProblemIsShownOnceForAsLongAsItLasts() {
        var alerts = RecordingAlerts()
        XCTAssertEqual(alerts.take([.noMic], at: 0), [.noMic])
        XCTAssertEqual(alerts.take([.noMic], at: 500), [])
        XCTAssertEqual(alerts.take([.noMic, .spaceLow(minutes: 30)], at: 501), [.spaceLow(minutes: 30)])
        XCTAssertEqual(alerts.take([], at: 502), [])
        XCTAssertEqual(alerts.take([.noMic], at: 700), [.noMic], "a new one")
        XCTAssertEqual(alerts.take([.systemSilent], at: 701), [], "only in the window")
    }

    func testALoosePlugCallsOnceAMinuteAndOneThatStaysOutIsNotMissed() {
        var alerts = RecordingAlerts()
        let shown = (0..<50).filter { !alerts.take($0 % 2 == 0 ? [.noMic] : [], at: Double($0)).isEmpty }
        XCTAssertEqual(shown, [0])
        XCTAssertEqual(alerts.take([.noMic], at: 51), [])
        XCTAssertEqual(alerts.take([.noMic], at: 61), [.noMic])
    }
}
