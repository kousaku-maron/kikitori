// Inspects one meeting folder of the development app: meeting.json, track lengths, levels, and clock alignment.
//
//   swift scripts/check-meeting.swift            # newest meeting
//   swift scripts/check-meeting.swift <folder>
//
// Alignment needs a sound that reaches both tracks (system audio played through the
// speakers, so the mic hears it too). It cross-correlates the loudest second near the
// start and near the end; the change in lag between the two is the drift.
import Accelerate
import AVFoundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

let meetingsRoot = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("kikitori-dev/meetings")

func newestMeeting() -> URL {
    let folders = (try? FileManager.default.contentsOfDirectory(
        at: meetingsRoot, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
    guard let newest = folders.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }).last else {
        fail("no meetings in \(meetingsRoot.path)")
    }
    return newest
}

func readMono(_ url: URL) -> (samples: [Float], rate: Double) {
    guard let file = try? AVAudioFile(forReading: url) else { fail("cannot open \(url.path)") }
    let format = file.processingFormat
    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length)) else {
        fail("cannot allocate buffer for \(url.lastPathComponent)")
    }
    if file.length > 0 {
        do { try file.read(into: buffer) } catch { fail("cannot read \(url.lastPathComponent): \(error)") }
    }
    let samples = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
    return (samples, format.sampleRate)
}

func dbfs(_ value: Float) -> String { value > 0 ? String(format: "%6.1f dBFS", 20 * log10(value)) : "  -inf dBFS" }

func levels(_ samples: [Float]) -> (peak: Float, rms: Float) {
    guard !samples.isEmpty else { return (0, 0) }
    var peak: Float = 0, rms: Float = 0
    vDSP_maxmgv(samples, 1, &peak, vDSP_Length(samples.count))
    vDSP_rmsqv(samples, 1, &rms, vDSP_Length(samples.count))
    return (peak, rms)
}

/// Start of the loudest `window`-sample block of `samples` inside `range`.
func loudestBlock(_ samples: [Float], in range: Range<Int>, window: Int) -> Int? {
    var best: (start: Int, energy: Float)?
    var start = range.lowerBound
    while start + window <= range.upperBound {
        var energy: Float = 0
        samples.withUnsafeBufferPointer { vDSP_svesq($0.baseAddress! + start, 1, &energy, vDSP_Length(window)) }
        if energy > (best?.energy ?? 0) { best = (start, energy) }
        start += window / 4
    }
    return best?.start
}

/// Lag (samples) of `mic` relative to `system` around `start`; positive means the mic hears it later.
func lag(mic: [Float], system: [Float], start: Int, window: Int, maxLag: Int) -> (lag: Int, score: Float)? {
    guard start - maxLag >= 0, start + window + maxLag <= mic.count, start + window <= system.count else { return nil }
    var result = [Float](repeating: 0, count: 2 * maxLag + 1)
    mic.withUnsafeBufferPointer { m in
        system.withUnsafeBufferPointer { s in
            vDSP_conv(m.baseAddress! + start - maxLag, 1, s.baseAddress! + start, 1,
                      &result, 1, vDSP_Length(result.count), vDSP_Length(window))
        }
    }
    var best: Float = 0
    var index: vDSP_Length = 0
    vDSP_maxmgvi(result, 1, &best, &index, vDSP_Length(result.count))
    var micEnergy: Float = 0, systemEnergy: Float = 0
    mic.withUnsafeBufferPointer { vDSP_svesq($0.baseAddress! + start - maxLag + Int(index), 1, &micEnergy, vDSP_Length(window)) }
    system.withUnsafeBufferPointer { vDSP_svesq($0.baseAddress! + start, 1, &systemEnergy, vDSP_Length(window)) }
    let score = best / max(sqrt(micEnergy * systemEnergy), .leastNonzeroMagnitude)
    return (Int(index) - maxLag, score)
}

let folder = CommandLine.arguments.count > 1 ? URL(fileURLWithPath: CommandLine.arguments[1]) : newestMeeting()
print("meeting: \(folder.path)")
if let json = try? String(contentsOf: folder.appendingPathComponent("meeting.json"), encoding: .utf8) {
    print(json)
} else {
    print("meeting.json: missing")
}

let mic = readMono(folder.appendingPathComponent("mic.caf"))
let system = readMono(folder.appendingPathComponent("system.caf"))
let rate = mic.rate
for (name, track) in [("mic   ", mic), ("system", system)] {
    let l = levels(track.samples)
    print(String(format: "%@ %10d frames  %9.3f s  @ %.0f Hz  peak %@  rms %@",
                 name, track.samples.count, Double(track.samples.count) / track.rate, track.rate, dbfs(l.peak), dbfs(l.rms)))
}
let diff = mic.samples.count - system.samples.count
print(String(format: "length diff (mic - system): %d frames = %.3f ms", diff, Double(diff) / rate * 1000))

let window = Int(rate)  // 1 s
let maxLag = Int(rate / 4)  // ±250 ms
let total = min(mic.samples.count, system.samples.count)
let edge = min(Int(rate * 30), total / 2)
var lags: [(String, Int, Float)] = []
for (label, range) in [("start", maxLag..<edge), ("end", (total - edge)..<(total - maxLag))] where !range.isEmpty {
    guard let block = loudestBlock(system.samples, in: range, window: window),
          let found = lag(mic: mic.samples, system: system.samples, start: block, window: window, maxLag: maxLag) else { continue }
    print(String(format: "alignment %@ @ %7.2f s: mic lags system by %+6d frames (%+.2f ms), correlation %.2f",
                 label, Double(block) / rate, found.lag, Double(found.lag) / rate * 1000, found.score))
    lags.append((label, found.lag, found.score))
}
if lags.count == 2 {
    let drift = lags[1].1 - lags[0].1
    let usable = lags.allSatisfy { $0.2 >= 0.3 }
    print(String(format: "drift start->end: %+d frames (%+.2f ms)%@", drift, Double(drift) / rate * 1000,
                 usable ? "" : "  [low correlation: mic probably did not hear the system audio; ignore]"))
}
