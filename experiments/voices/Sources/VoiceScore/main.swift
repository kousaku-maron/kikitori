import Foundation
import SpeakerCues

// VoiceScore <truth.rttm> <voices.rttm> [seconds the Meet page was visible from the start ...]
//
// Pretends that Meet was visible only for the first part of the meeting, lights the tile of each
// person who spoke then, and asks SpeakerNamer for the name of every 0.4 s of speech, which stands
// for a word, after that part. Prints how much time got the right name, a wrong one, and none.

struct Turn { var start: Double; var end: Double; var who: String }

func readRTTM(_ path: String) throws -> [Turn] {
    try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n").compactMap { line in
        let fields = line.split(separator: " ")
        guard fields.count > 7, fields[0] == "SPEAKER", let start = Double(fields[3]), let length = Double(fields[4]), length > 0 else { return nil }
        return Turn(start: start, end: start + length, who: String(fields[7]))
    }
}

let arguments = CommandLine.arguments.dropFirst()
guard arguments.count >= 2 else { fatalError("VoiceScore <truth.rttm> <voices.rttm> [visible seconds ...]") }
let truth = try readRTTM(arguments[1])
let voices = try readRTTM(arguments[2]).map { SpeakerCue(start: $0.start, end: $0.end, who: .voice($0.who), source: .voice) }
let length = truth.map(\.end).max() ?? 0

/// Meet lights a tile about 0.5 s after the voice starts and turns it off about 0.8 s after it ends.
func markers(until visible: Double) -> [SpeakerCue] {
    truth.compactMap { turn in
        let (start, end) = (turn.start + 0.5, min(turn.end + 0.8, visible))
        return end > start ? SpeakerCue(start: start, end: end, who: .person(turn.who), source: .ax) : nil
    }
}

func score(_ namer: SpeakerNamer, from: Double) -> String {
    var (right, wrong, none) = (0.0, 0.0, 0.0)
    for turn in truth where turn.start >= from {
        var at = turn.start
        while at < turn.end {
            let end = min(at + 0.4, turn.end)
            // Words said over someone else's have no single right answer.
            if !truth.contains(where: { $0.who != turn.who && $0.start < end && $0.end > at }) {
                switch namer.name(from: at, to: end) {
                case turn.who?: right += end - at
                case nil: none += end - at
                default: wrong += end - at
                }
            }
            at = end
        }
    }
    let total = right + wrong + none
    return String(format: "%4.0f s of speech  right %5.1f%%  wrong %4.1f%%  none %5.1f%%", total, 100 * right / total, 100 * wrong / total, 100 * none / total)
}

let visibles = arguments.dropFirst(2).compactMap(Double.init)
for visible in visibles.isEmpty ? [length * 0.1, length * 0.25, length * 0.5] : visibles {
    let lit = markers(until: visible)
    print(String(format: "visible %4.0f s, then hidden:", visible), score(SpeakerNamer(cues: lit + voices), from: visible + 1))
}
let all = markers(until: .infinity)
print("visible all the time, page only: ", score(SpeakerNamer(cues: all), from: 0))
print("visible all the time, with voices:", score(SpeakerNamer(cues: all + voices), from: 0))
