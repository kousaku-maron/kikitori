import XCTest
@testable import SpeakerCues

final class MicGateTests: XCTestCase {
    func testHoldsAudioUntilItIsSettledAndKeepsNoSamplesOfAMute() {
        let muted = MutedTime([.init(start: 0.5, state: .muted), .init(start: 0.8, state: .open)])
        var gate = MicGate(rate: 10)
        XCTAssertEqual(gate.pass([0, 1, 2, 3], muted: MutedTime(), settledUntil: 0), [])
        XCTAssertEqual(gate.pass([4, 5], muted: MutedTime(), settledUntil: 0.3), [.heard([0, 1, 2], start: 0)])
        XCTAssertEqual(gate.pass([6, 7, 8, 9], muted: muted, settledUntil: 0.9),
                       [.heard([3, 4], start: 3), .muted(count: 3, start: 5), .heard([8], start: 8)])
        XCTAssertEqual(gate.pass([], muted: muted, settledUntil: 0.9), [])
        XCTAssertEqual(gate.pass([10], muted: muted, settledUntil: .infinity), [.heard([9, 10], start: 9)], "nobody watches the page any more")
    }

    /// Without a page to read, everything goes on at once, as before.
    func testPassesEverythingAtOnceWhenNobodyWatches() {
        var gate = MicGate(rate: 16_000)
        XCTAssertEqual(gate.pass([1, 2, 3], muted: MutedTime(), settledUntil: .infinity), [.heard([1, 2, 3], start: 0)])
        XCTAssertEqual(gate.pass([4], muted: MutedTime(), settledUntil: .infinity), [.heard([4], start: 3)])
    }

    /// Whatever the user does, each frame comes out once and in order, and in the way the file says later.
    func testLiveAndFinalAgreeOnEveryFrame() {
        var tracker = MuteTracker()
        var gate = MicGate(rate: 100)
        var pieces: [MicPiece] = []
        for i in 0..<300 {
            let time = Double(i) * 0.2
            tracker.look((i / 17) % 3 == 1 ? .muted : (i / 5) % 7 == 3 ? .unknown : .open, at: time)
            pieces += gate.pass((0..<20).map { Float(i * 20 + $0) }, muted: MutedTime(tracker.changes), settledUntil: tracker.settledUntil)
        }
        _ = tracker.finish()
        pieces += gate.pass([], muted: MutedTime(tracker.changes), settledUntil: .infinity)
        var next = 0
        var isMuted: [Bool] = []
        for piece in pieces {
            switch piece {
            case .heard(let samples, let start):
                XCTAssertEqual(start, next)
                XCTAssertEqual(samples, samples.indices.map { Float(start + $0) })
                next += samples.count
                isMuted += samples.map { _ in false }
            case .muted(let count, let start):
                XCTAssertEqual(start, next)
                next += count
                isMuted += Array(repeating: true, count: count)
            }
        }
        XCTAssertEqual(next, 6000)
        let final = MutedTime(tracker.changes).cut(0..<6000, rate: 100).flatMap { Array(repeating: $0.isMuted, count: $0.frames.count) }
        XCTAssertEqual(isMuted.indices.filter { isMuted[$0] != final[$0] }, [])
        XCTAssertTrue(final.contains(true) && final.contains(false))
    }
}
