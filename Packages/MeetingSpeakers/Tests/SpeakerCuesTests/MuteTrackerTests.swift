import Foundation
import MeetModel
import XCTest
@testable import SpeakerCues

final class MuteTrackerTests: XCTestCase {
    private let muteLag = MuteTracker.muteLag
    private let lag = MuteTracker.unmuteLag

    /// Looks every 0.2 s at what `state` says, and gives back when the user counts as muted.
    private func muted(until end: Double, _ state: (Double) -> MicState?) -> [Range<Double>] {
        var tracker = MuteTracker()
        for i in 0...Int(end / 0.2) {
            let time = Double(i) * 0.2
            if let state = state(time) { tracker.look(state, at: time) }
        }
        _ = tracker.finish()
        return MutedTime(tracker.changes).stretches
    }

    private func check(_ found: [Range<Double>], _ expected: [Range<Double>], line: UInt = #line) {
        XCTAssertEqual(found.count, expected.count, "\(found)", line: line)
        for (a, b) in zip(found, expected) {
            XCTAssertEqual(a.lowerBound, b.lowerBound, accuracy: 0.01, line: line)
            if b.upperBound == .infinity { XCTAssertEqual(a.upperBound, .infinity, line: line) } else {
                XCTAssertEqual(a.upperBound, b.upperBound, accuracy: 0.01, line: line)
            }
        }
    }

    func testMutedTimeIsPutBeforeTheLooksThatShowedIt() {
        check(muted(until: 20) { $0 < 5 ? .open : $0 < 12 ? .muted : .open }, [5 - muteLag..<12 - lag])
    }

    func testMutedFromTheFirstLookOnAndToTheEnd() {
        check(muted(until: 20) { _ in .muted }, [0..<Double.infinity])
    }

    func testNobodyKnowingMeansNotMuted() {
        check(muted(until: 20) { _ in .unknown }, [])
        check(muted(until: 20) { $0 < 10 ? .muted : .unknown }, [0..<9.8 - lag])
        // The recording ends before it is certain that the call is gone.
        check(muted(until: 11) { $0 < 10 ? .muted : .unknown }, [0..<9.8 - lag])
    }

    func testAShortBlinkWhileMutedStaysMutedAndALongOneDoesNot() {
        let short = MuteTracker.longestBlink - 1, long = MuteTracker.longestBlink + 2
        check(muted(until: 30) { $0 < 10 || $0 > 10 + short ? .muted : .unknown }, [0..<Double.infinity])
        check(muted(until: 30) { $0 < 10 || $0 > 10 + long ? .muted : .unknown }, [0..<9.8 - lag, 10.2 + long..<Double.infinity])
        check(muted(until: 30) { $0 < 10 ? .muted : $0 < 10 + short ? .unknown : .open }, [0..<9.8 - lag])
        check(muted(until: 30) { $0 < 10 || $0 > 10 + short ? .open : .unknown }, [])
    }

    func testLooksThatStopComingAreNoAnswer() {
        check(muted(until: 30) { $0 < 10 || $0 > 20 ? .muted : nil }, [0..<9.8 - lag, 20.2..<Double.infinity])
    }

    func testAPageThatHangsDoesNotHoldTheTextBack() {
        var tracker = MuteTracker()
        for i in 0...10 { tracker.look(.muted, at: Double(i) * 0.2) }
        XCTAssertEqual(tracker.wait(until: 2.9), [])
        XCTAssertEqual(tracker.settledUntil, 2 - lag, accuracy: 0.01)
        XCTAssertEqual(tracker.wait(until: 3.5), [], "it may be a blink")
        XCTAssertEqual(tracker.wait(until: 7), [MicChange(start: 2 - lag, state: .unknown)])
        XCTAssertEqual(tracker.settledUntil, 7)
    }

    func testALookThatComesAfterItWasGivenUpIsIgnored() {
        var tracker = MuteTracker()
        tracker.look(.open, at: 1)
        tracker.look(.unknown, at: 3)
        XCTAssertEqual(tracker.look(.muted, at: 1.2), [])
        XCTAssertEqual(tracker.settledUntil, 3)
    }

    /// The live transcription acts on each moment once it is settled, so a later look must not change it.
    /// And whatever the looks say, words are lost only within `lag` before the user mutes.
    func testRandomCallsNeverLoseWordsNorChangeWhatWasSettled() {
        for seed in 0..<300 {
            var random = Seeded(state: UInt64(seed) + 1)
            var switches: [(at: Double, muted: Bool)] = [(0, Bool.random(using: &random))]
            var hidden: [Range<Double>] = []
            while switches.last!.at < 60 {
                switches.append((switches.last!.at + Double.random(in: 0.7...9, using: &random), !switches.last!.muted))
                if Int.random(in: 0..<3, using: &random) == 0 {
                    let from = switches.last!.at + Double.random(in: 0...2, using: &random)
                    hidden.append(from..<from + Double.random(in: 0.3...8, using: &random))
                }
            }
            func isMuted(_ time: Double) -> Bool { switches.last { $0.at <= time }!.muted }

            var tracker = MuteTracker()
            var time = 0.0
            var settled: [(until: Double, changes: [MicChange])] = []
            while time < 60 {
                // The page is late, but never goes back. With the time to the next look that makes `muteLag`.
                let shown = switches.last { $0.at + (Double(Int($0.at * 1000) % 100) / 100) * (muteLag - 0.25) <= time }!.muted
                tracker.look(hidden.contains { $0.contains(time) } ? .unknown : shown ? .muted : .open, at: time)
                settled.append((tracker.settledUntil, tracker.changes))
                time += Double.random(in: 0.19...0.25, using: &random)
            }
            _ = tracker.finish()
            let final = MutedTime(tracker.changes)
            func contains(_ muted: MutedTime, _ time: Double) -> Bool { muted.stretches.contains { $0.contains(time) } }

            for t in stride(from: 0.05, to: 59, by: 0.1) where contains(final, t) && !isMuted(t) {
                let blink = hidden.contains { $0.lowerBound - lag < t && t < $0.upperBound + lag }
                XCTAssertTrue(isMuted(t + muteLag) || blink, "seed \(seed): words at \(t) are lost")
            }
            // Nothing said while muted gets through for longer than it takes to unmute, unless nobody could see.
            for t in stride(from: 1, to: 59, by: 0.1) where !contains(final, t) && isMuted(t) {
                let unseen = hidden.contains { $0.lowerBound - lag - 0.3 < t && t < $0.upperBound + 0.5 }
                XCTAssertTrue(!isMuted(t + lag) || unseen, "seed \(seed): \(t) gets through")
            }
            for (i, then) in settled.enumerated() {
                let from = i == 0 ? 0 : settled[i - 1].until
                XCTAssertGreaterThanOrEqual(then.until, from, "seed \(seed)")
                for t in stride(from: from, to: then.until, by: 0.05) {
                    XCTAssertEqual(contains(MutedTime(then.changes), t), contains(final, t), "seed \(seed): changed at \(t)")
                }
            }
        }
    }

    // MARK: What the windows say

    private func reading(_ place: Place = .page, inCall: Bool = true, muted: Bool?) -> Reading {
        Reading(place: place, participants: [], speaking: [], inCall: inCall, micMuted: muted)
    }

    func testOnlyACallThatAnswersCountsAndCallsMustAgree() {
        XCTAssertEqual(MicState([]), .unknown)
        XCTAssertEqual(MicState([reading(muted: true)]), .muted)
        XCTAssertEqual(MicState([reading(muted: false)]), .open)
        XCTAssertEqual(MicState([reading(muted: nil)]), .unknown)
        XCTAssertEqual(MicState([reading(inCall: false, muted: true)]), .unknown, "the page before joining")
        XCTAssertEqual(MicState([reading(muted: nil), reading(.miniWindow, muted: true)]), .muted)
        XCTAssertEqual(MicState([reading(muted: true), reading(muted: false)]), .unknown, "two calls")
    }

    func testAWindowThatComesBackIsBelievedFromItsSecondReading() {
        var tracker = MuteTracker()
        tracker.look([reading(muted: true)], at: 0)
        tracker.look([reading(muted: true)], at: 0.2)
        XCTAssertEqual(tracker.changes, [MicChange(start: 0.2, state: .muted)])
        for i in 2..<40 { tracker.look([], at: Double(i) * 0.2) }  // hidden, and unmuted there
        tracker.look([reading(muted: true)], at: 8)  // the old tree
        tracker.look([reading(muted: false)], at: 8.2)
        XCTAssertEqual(tracker.changes.map(\.state), [.muted, .unknown, .open])
    }

    /// The recording goes on after a call that was left muted, and the user talks.
    func testWhatIsSaidAfterTheCallIsNotMuted() {
        let over = reading(inCall: false, muted: nil)
        func call(then after: [Reading], rejoinedAt: Double = .infinity) -> (MutedTime, settled: Double) {
            var tracker = MuteTracker()
            var settled = 0.0
            for i in 0..<100 {
                let time = Double(i) * 0.2
                tracker.look(time < 10 || time > rejoinedAt ? [reading(muted: true)] : after, at: time)
                if i == 51 { settled = tracker.settledUntil }
            }
            _ = tracker.finish()
            return (MutedTime(tracker.changes), settled)
        }
        let left = call(then: [over])
        check(left.0.stretches, [0.2..<9.8 - lag])
        XCTAssertEqual(left.settled, 10.2, accuracy: 0.01, "the live text need not wait")
        // The page before joining has the same microphone button, and it says muted.
        check(call(then: [reading(inCall: false, muted: true)]).0.stretches, [0.2..<9.8 - lag])
        check(call(then: []).0.stretches, [0.2..<9.8 - lag])
        // A second call soon after: what was said between the two stays.
        check(call(then: [over], rejoinedAt: 12).0.stretches, [0.2..<9.8 - lag, 12.2..<Double.infinity])
        // The small window alone is empty while it opens, and that is not the end of the call.
        check(call(then: [reading(.miniWindow, inCall: false, muted: nil)], rejoinedAt: 11).0.stretches, [0.2..<Double.infinity])
    }

    // MARK: Stretches and the file

    func testCutsFramesAtEveryEdge() {
        let muted = MutedTime([.init(start: 1, state: .muted), .init(start: 2, state: .open), .init(start: 3, state: .muted)])
        func cut(_ frames: Range<Int>) -> [String] { muted.cut(frames, rate: 10).map { "\($0.frames)\($0.isMuted ? " muted" : "")" } }
        XCTAssertEqual(cut(0..<40), ["0..<10", "10..<20 muted", "20..<30", "30..<40 muted"])
        XCTAssertEqual(cut(12..<18), ["12..<18 muted"])
        XCTAssertEqual(cut(20..<30), ["20..<30"])
        XCTAssertEqual(cut(15..<15), [])
        XCTAssertEqual(MutedTime().cut(0..<5, rate: 10).map(\.frames), [0..<5])
        XCTAssertEqual(muted.windows(count: 6, width: 4, rate: 10), [false, false, true, true, true, false], "any part of a window")
    }

    func testTheFileKeepsTheChangesAndSkipsWhatItCannotRead() {
        let changes = [MicChange(start: 0, state: .open), .init(start: 12.34, state: .muted), .init(start: 15, state: .unknown)]
        XCTAssertEqual(MicLog.decode(MicLog.encode(changes)), changes)
        XCTAssertEqual(String(decoding: MicLog.encode([changes[1]]), as: UTF8.self), "{\"start\":12.34,\"state\":\"muted\"}\n")
        let later = Data("{\"start\":1,\"state\":\"muted\",\"new\":1}\n{\"start\":2,\"state\":\"whispering\"}\n{\"sta".utf8)
        XCTAssertEqual(MicLog.decode(later), [.init(start: 1, state: .muted), .init(start: 2, state: .unknown)])
        XCTAssertEqual(MutedTime(MicLog.decode(later)).stretches, [1..<2])
    }
}

private struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state ^ (state >> 29)
    }
}
