import XCTest
@testable import Kikitori

final class ChunkingTests: XCTestCase {
    /// Tone bursts (speech stand-ins) separated by silence, at 16 kHz.
    private func signal(_ pattern: [(seconds: Double, loud: Bool)]) -> [Float] {
        var samples: [Float] = []
        for part in pattern {
            let count = Int(part.seconds * 16_000)
            samples += (0..<count).map { part.loud ? 0.3 * sin(Float($0) * 0.2) : Float.random(in: -0.0003...0.0003) }
        }
        return samples
    }

    private func seconds(_ frames: Range<Int>) -> (start: Double, duration: Double) {
        (Double(frames.lowerBound) / 16_000, Double(frames.count) / 16_000)
    }

    func testFinalSplitterLeavesOutLongSilenceAndKeepsTimes() {
        let audio = signal([(2, false), (5, true), (10, false), (4, true), (1, false)])
        let chunks = FinalSplitter.split(levels: SpeechActivity.frameLevels(audio[...])).map(seconds)
        XCTAssertEqual(chunks.count, 2)
        XCTAssertEqual(chunks[0].start, 2, accuracy: 0.4)
        XCTAssertEqual(chunks[1].start, 17, accuracy: 0.4)
        XCTAssertLessThan(chunks.map(\.duration).reduce(0, +), 11)
    }

    func testFinalSplitterRespectsTheSizeLimit() {
        let chunks = FinalSplitter.split(levels: SpeechActivity.frameLevels(signal([(25, true)])[...]), maxChunk: 10).map(seconds)
        XCTAssertTrue(chunks.allSatisfy { $0.duration <= 10.01 })
        XCTAssertEqual(chunks.map(\.duration).reduce(0, +), 25, accuracy: 0.1)
    }

    /// 20 ms levels: each part holds steady at `level` dBFS, give or take what real sound varies by.
    private func levels(_ pattern: [(seconds: Double, level: Float)]) -> [Float] {
        pattern.flatMap { part in (0..<Int(part.seconds * 50)).map { part.level + Float($0 % 7) - 3 } }
    }

    func testFinalSplitterKeepsAVeryQuietRecording() {
        let chunks = FinalSplitter.split(levels: levels([(5, -80), (8, -56), (10, -80), (6, -56), (5, -80)])).map(seconds)
        XCTAssertEqual(chunks.count, 2)
        XCTAssertEqual(chunks[0].start, 5, accuracy: 0.4)
        XCTAssertEqual(chunks[0].duration, 8.6, accuracy: 0.4)
        XCTAssertEqual(chunks[1].start, 23, accuracy: 0.4)
    }

    func testFinalSplitterFindsNoSpeechInSteadyNoise() {
        for level: Float in [-90, -75, -60, -52] {
            XCTAssertTrue(FinalSplitter.split(levels: levels([(60, level)])).isEmpty, "\(level) dBFS")
        }
    }

    func testTheOthersMaySpeakOnAfterTheMicrophoneEnds() {
        let others = [Bool](repeating: true, count: 60 * 50)
        let mic = levels([(5, -90), (5, -25)])
        XCTAssertEqual(FinalSplitter.split(levels: mic, others: others).count, 1)
        XCTAssertEqual(FinalSplitter.split(levels: [], others: others), [])
    }

    func testAQuietMicrophoneKeepsMyVoiceButNotTheEchoOfTheOthers() {
        // The others speak from 5 to 15 s and leave an echo as quiet as my answer at 20 s.
        let others = levels([(5, -90), (10, -25), (20, -90)]).map { $0 > -40 }
        let mic = levels([(5, -80), (10, -55), (5, -80), (6, -55), (9, -80)])
        let chunks = FinalSplitter.split(levels: mic, others: others).map(seconds)
        XCTAssertEqual(chunks.count, 1)
        XCTAssertEqual(chunks.first?.start ?? 0, 20, accuracy: 0.4)
    }
}
