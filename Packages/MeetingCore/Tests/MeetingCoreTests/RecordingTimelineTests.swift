import XCTest
@testable import MeetingCore

final class RecordingTimelineTests: XCTestCase {
    func testSoundThatFollowsNeedsNoSilenceEvenWhenItsTimesShake() {
        var timeline = RecordingTimeline(start: 100)
        for (index, shake) in [0, 0.004, -0.004, 0.02, 0].enumerated() {
            let (silence, written) = timeline.take(from: 100 + Double(index) * 0.1 + shake, seconds: 0.1, isFirst: false)
            XCTAssertEqual(silence, 0)
            XCTAssertEqual(written, 0)
        }
        XCTAssertEqual(timeline.end, 100.5, accuracy: 0.001)
    }

    func testAGapBecomesAsMuchSilenceWhetherItIsFilledAtOnceOrWhileItLasts() {
        var timeline = RecordingTimeline(start: 0)
        _ = timeline.take(from: 0, seconds: 1, isFirst: true)
        XCTAssertEqual(timeline.take(from: 4, seconds: 1, isFirst: false).silence, 3, accuracy: 0.001)
        var silence = 0.0
        for now in stride(from: 5.0, to: 9, by: 0.1) { silence += timeline.wait(until: now) }
        silence += timeline.take(from: 9, seconds: 1, isFirst: true).silence
        XCTAssertEqual(silence, 4, accuracy: 0.001)
        XCTAssertEqual(timeline.end, 10, accuracy: 0.001)
    }

    func testNewDevicesDoNotRepeatWhatTheOldOnesRecorded() {
        var timeline = RecordingTimeline(start: 0)
        _ = timeline.take(from: 0, seconds: 1, isFirst: true)
        let (silence, written) = timeline.take(from: 0.98, seconds: 0.1, isFirst: true)
        XCTAssertEqual(silence, 0)
        XCTAssertEqual(written, 0.02, accuracy: 0.001)
    }

    func testSoundThatOnlyWaitedForItsTurnGetsNoSilenceBeforeIt() {
        var timeline = RecordingTimeline(start: 0)
        _ = timeline.take(from: 0, seconds: 1, isFirst: true)
        XCTAssertEqual(timeline.wait(until: 4), 0, "the Mac was busy, and the sound comes next")
        XCTAssertEqual(timeline.take(from: 1, seconds: 3, isFirst: false).silence, 0)
        XCTAssertEqual(timeline.wait(until: 4.1), 0)
        XCTAssertEqual(timeline.end, 4)
    }
}
