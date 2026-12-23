import Accelerate
import Foundation
import MeetingCore

/// 16 kHz mono audio of one speaker, placed on the meeting timeline.
struct AudioChunk {
    let speaker: Speaker
    let startFrame: Int64
    let samples: [Float]

    static let rate = EchoCancelPipeline.rate
    var start: Double { Double(startFrame) / Self.rate }
    var duration: Double { Double(samples.count) / Self.rate }
}

/// Speech detection on 20 ms frames: a frame is speech when it is 12 dB above the quietest
/// tenth of the frames, with the threshold kept between `quietest` and -40 dBFS so that steady
/// loud audio (no pauses) still counts and residual echo (about -55 dBFS) does not.
enum SpeechActivity {
    static let frame = Int(AudioChunk.rate) / 50

    static func frameLevels(_ samples: ArraySlice<Float>) -> [Float] {
        samples.withUnsafeBufferPointer { buffer in
            stride(from: 0, to: buffer.count - frame + 1, by: frame).map { start in
                var power: Float = 0
                vDSP_measqv(buffer.baseAddress! + start, 1, &power, vDSP_Length(frame))
                return 10 * log10(max(power, 1e-12))
            }
        }
    }

    /// The lowest threshold for a track recorded at a normal level.
    static let quietest: Float = -50

    static func speechFrames(_ levels: [Float], quietest: Float = quietest) -> [Bool] {
        guard !levels.isEmpty else { return [] }
        let floor = levels.sorted()[levels.count / 10]
        let threshold = min(max(floor + 12, quietest), -40)
        return levels.map { $0 > threshold }
    }

    /// The same for a whole track, which may be recorded so quietly that its speech stays below
    /// -50 dBFS: the threshold then goes down to 15 dB under the track's loudest hundredth.
    ///
    /// On the microphone, `others` says when the other side spoke. What is left of their echo is
    /// as quiet as a quiet voice, so at those times the normal threshold stays.
    ///
    /// Frames that are `muted` hold no speech, and say nothing about how loud the others are.
    static func speechFrames(track levels: [Float], others: [Bool] = [], muted: [Bool] = []) -> [Bool] {
        let echo = spread(others, by: 15, count: levels.count)  // 300 ms: the room's echo comes late
        let heard = muted.contains(true) ? levels.indices.filter { !muted[$0] } : Array(levels.indices)
        var speech = [Bool](repeating: false, count: levels.count)
        for (index, isSpeech) in zip(heard, speechFrames(heard.map { levels[$0] }, echo: heard.map { echo[$0] })) {
            speech[index] = isSpeech
        }
        return speech
    }

    private static func speechFrames(_ levels: [Float], echo: [Bool]) -> [Bool] {
        let speech = speechFrames(levels)
        let own = zip(levels, echo).filter { !$0.1 }.map(\.0)
        guard !own.isEmpty else { return speech }
        let loud = own.sorted()[own.count * 99 / 100]
        guard loud - 15 < quietest else { return speech }
        let quiet = speechFrames(levels, quietest: max(loud - 15, -70))
        return levels.indices.map { speech[$0] || (quiet[$0] && !echo[$0]) }
    }

    /// The two tracks need not be equally long, so `frames` may go on after `count`.
    private static func spread(_ frames: [Bool], by reach: Int, count: Int) -> [Bool] {
        var spread = [Bool](repeating: false, count: count)
        for (index, isOn) in frames.prefix(count + reach).enumerated() where isOn {
            for near in max(index - reach, 0)..<min(index + reach + 1, count) where !spread[near] { spread[near] = true }
        }
        return spread
    }

    static func speechSeconds(_ samples: ArraySlice<Float>) -> Double {
        Double(speechFrames(frameLevels(samples)).filter { $0 }.count) * Double(frame) / AudioChunk.rate
    }

    /// Index (in frames of 20 ms) of the start of the quietest `width`-frame window in `range`.
    static func quietest(_ levels: [Float], in range: Range<Int>, width: Int) -> Int {
        var best = (index: range.lowerBound, level: Float.infinity)
        var index = range.lowerBound
        while index + width <= min(range.upperBound, levels.count) {
            let level = levels[index..<index + width].max() ?? 0
            if level < best.level { best = (index, level) }
            index += 1
        }
        return best.index
    }
}

/// Splits a whole track for the final pass, working on its 20 ms levels: cuts at silences of
/// 0.6 s or more, leaves out silent stretches (3 s or longer) and chunks with under
/// `minSpeech` seconds of speech, and packs the rest into chunks of at most `maxChunk` seconds.
/// Returns ranges of 16 kHz frames; the audio is read only when a chunk is transcribed.
enum FinalSplitter {
    /// For the microphone, `others` are the frames in which the other side spoke, and `muted` those in
    /// which the user was muted: no chunk holds any of them, or reaches across them.
    static func split(levels: [Float], others: [Bool] = [], muted: [Bool] = [],
                      maxChunk: Double = 300, minSpeech: Double = 0.5) -> [Range<Int>] {
        let speech = SpeechActivity.speechFrames(track: levels, others: others, muted: muted)
        guard muted.contains(true) else {
            return split(levels.indices, levels: levels, speech: speech, maxChunk: maxChunk, minSpeech: minSpeech)
        }
        return levels.indices.split { muted[$0] }.flatMap {
            split($0.startIndex..<$0.endIndex, levels: levels, speech: speech, maxChunk: maxChunk, minSpeech: minSpeech)
        }
    }

    private static func split(_ frames: Range<Int>, levels: [Float], speech: [Bool], maxChunk: Double, minSpeech: Double) -> [Range<Int>] {
        let frame = SpeechActivity.frame
        // Speech regions, padded by 300 ms and merged across gaps shorter than 0.6 s.
        let pad = 15, minGap = 30
        var regions: [Range<Int>] = []
        var index = frames.lowerBound
        while index < frames.upperBound {
            guard speech[index] else { index += 1; continue }
            var end = index
            while end < frames.upperBound, speech[end] { end += 1 }
            let region = max(index - pad, frames.lowerBound)..<min(end + pad, frames.upperBound)
            if let last = regions.last, region.lowerBound - last.upperBound < minGap {
                regions[regions.count - 1] = last.lowerBound..<region.upperBound
            } else {
                regions.append(region)
            }
            index = end
        }
        // Pack consecutive regions into chunks; silence between regions inside a chunk is kept
        // so the times stay on the original timeline.
        let maxFrames = Int(maxChunk * AudioChunk.rate) / frame
        var chunks: [Range<Int>] = []
        var current: Range<Int>?
        func emit(_ range: Range<Int>) {
            let speechSeconds = Double(speech[range].filter { $0 }.count) * Double(frame) / AudioChunk.rate
            guard speechSeconds >= minSpeech else { return }
            chunks.append(range.lowerBound * frame..<range.upperBound * frame)
        }
        for region in regions {
            // A region longer than the limit is cut at its quietest points.
            var region = region
            while region.count > maxFrames {
                if let open = current { emit(open); current = nil }
                let cut = region.lowerBound + SpeechActivity.quietest(
                    Array(levels[region]), in: (maxFrames * 3 / 4)..<maxFrames, width: 10) + 5
                emit(region.lowerBound..<cut)
                region = cut..<region.upperBound
            }
            if let open = current, region.upperBound - open.lowerBound <= maxFrames, region.lowerBound - open.upperBound < 150 {
                current = open.lowerBound..<region.upperBound
            } else {
                if let open = current { emit(open) }
                current = region
            }
        }
        if let open = current { emit(open) }
        return chunks
    }
}
