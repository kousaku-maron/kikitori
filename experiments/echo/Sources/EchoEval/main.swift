// Compares echo cancellers on a real speaker recording.
//
//   swift run -c release EchoEval <meeting folder> <near.wav> [near-start-seconds] [out dir]
//   swift run -c release EchoEval apply <meeting folder> [out dir]   (real recording, see Apply.swift)
//
// The meeting must be recorded with the owner silent and far-end speech played through
// the speakers, so mic.caf holds only echo + room noise. Clean near-end speech is added
// digitally at near-start, then each canceller runs twice (with and without it).
// The difference of the two outputs is what survived of the near-end voice.
import Foundation

let args = CommandLine.arguments
if args.count >= 3, args[1] == "apply" {
    applyToRealRecording(folder: URL(fileURLWithPath: args[2]),
                         outDir: URL(fileURLWithPath: args.count > 3 ? args[3] : "echo-out"))
    exit(0)
}
guard args.count >= 3 else { fail("usage: EchoEval <meeting folder> <near.wav> [near-start-seconds] [out dir]") }
let folder = URL(fileURLWithPath: args[1])
let micEcho = readMono16k(folder.appendingPathComponent("mic.caf"))
let system = readMono16k(folder.appendingPathComponent("system.caf"))
let nearClean = readMono16k(URL(fileURLWithPath: args[2]))
let nearStart = Int((args.count > 3 ? Double(args[3])! : 38) * rate)
let outDir = URL(fileURLWithPath: args.count > 4 ? args[4] : "echo-out")
try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

let count = min(micEcho.count, system.count)
let frame = Int(rate) / 50  // 20 ms activity frames

// Align the reference: shift it so its bulk delay to the mic is a small positive margin.
let delay = bulkDelay(mic: micEcho, ref: system, maxLag: Int(rate) / 4)
let margin = Int(rate) * 30 / 1000  // 30 ms: the echo starts several ms before the correlation peak
let shift = max(delay - margin, 0)
let ref = [Float](repeating: 0, count: shift) + system[0..<(count - shift)]
print(String(format: "bulk delay mic vs system: %d samples (%.1f ms); reference shifted by %.1f ms",
             delay, Double(delay) / rate * 1000, Double(shift) / rate * 1000))

// Near-end placed with its level set relative to the echo, like a voice close to the laptop.
var near = [Float](repeating: 0, count: count)
let nearEnd = min(nearStart + nearClean.count, count)
for i in nearStart..<nearEnd { near[i] = nearClean[i - nearStart] }

func active(_ x: [Float], thresholdDb: Float) -> [Bool] {
    stride(from: 0, to: count - frame, by: frame).map { db(energy(x[$0..<$0 + frame]) / Float(frame)) > thresholdDb }
}
let farActive = active(system, thresholdDb: -50)
let nearActive = active(near, thresholdDb: -60)

func meanPower(_ x: [Float], where mask: [Bool]) -> Float {
    var e: Float = 0, n = 0
    for (k, on) in mask.enumerated() where on { e += energy(x[k * frame..<(k + 1) * frame]); n += frame }
    return n > 0 ? e / Float(n) : 0
}
let farOnly = zip(farActive, nearActive).map { $0 && !$1 }
// Split far-only frames into the first 10 s of far-end speech (canceller converging) and the rest.
let convergenceFrames = Int(rate) * 10 / frame
var farSeen = 0
let farEarly = farOnly.map { on -> Bool in if on { farSeen += 1 }; return on && farSeen <= convergenceFrames }
let farLate = zip(farOnly, farEarly).map { $0 && !$1 }
let nearOnly = zip(farActive, nearActive).map { !$0 && $1 }
let doubleTalk = zip(farActive, nearActive).map { $0 && $1 }

let echoPower = meanPower(micEcho, where: farOnly)
let nearTargetDb: Float = 10  // near-end 10 dB above the echo during far-end speech
let nearGain = sqrt(echoPower * pow(10, nearTargetDb / 10) / max(meanPower(near, where: nearActive), 1e-12))
near = near.map { $0 * nearGain }
let micWithNear = zip(micEcho, near).map(+)
print(String(format: "echo return loss (system → mic, far-only frames): %.1f dB; near-end set %.0f dB above echo",
             db(meanPower(system, where: farOnly) / echoPower), nearTargetDb))
print(String(format: "mic level: echo (far-only) %.1f dBFS", db(echoPower)))
print(String(format: "20 ms frames: far-only %d, near-only %d, double-talk %d",
             farOnly.filter { $0 }.count, nearOnly.filter { $0 }.count, doubleTalk.filter { $0 }.count))
writeWav(micWithNear, to: outDir.appendingPathComponent("input.wav"))

let cancellers: [Canceller] = [
    Passthrough(),
    Speex(filterMs: 128), Speex(filterMs: 256, aligned: false), Speex(filterMs: 128, suppress: true),
    WebRTCAEC3(), WebRTCAEC3(aligned: false), WebRTCAEC3(noiseSuppression: true),
    LinearOracle(taps: 4096),
]

print("")
print("canceller                 echo removed   echo removed   echo removed   near kept     near kept")
print("                          first 10 s     after 10 s     double-talk    near-only     double-talk")
for canceller in cancellers {
    let started = Date()
    let reference = canceller.aligned ? ref : Array(system[0..<count])
    let outEcho = canceller.process(mic: micEcho, ref: reference)
    let outBoth = canceller.process(mic: micWithNear, ref: reference)
    let n = min(outEcho.count, outBoth.count, count) / frame * frame
    let survived = (0..<n).map { outBoth[$0] - outEcho[$0] }
    func trimmed(_ m: [Bool]) -> [Bool] { Array(m.prefix(n / frame)) }
    // Echo left during double-talk = output minus surviving near-end ≈ outEcho.
    func removed(_ mask: [Bool]) -> Float {
        db(meanPower(micEcho, where: trimmed(mask)) / meanPower(Array(outEcho.prefix(n)), where: trimmed(mask)))
    }
    let removedEarly = removed(farEarly), removedLate = removed(farLate)
    let removedDT = removed(doubleTalk)
    let keptNear = db(meanPower(survived, where: trimmed(nearOnly)) / meanPower(near, where: trimmed(nearOnly)))
    let keptDT = db(meanPower(survived, where: trimmed(doubleTalk)) / meanPower(near, where: trimmed(doubleTalk)))
    print(String(format: "%@ %6.1f dB      %6.1f dB      %6.1f dB      %+6.1f dB     %+6.1f dB    (%.1fs)",
                 canceller.name.padding(toLength: 25, withPad: " ", startingAt: 0) as NSString,
                 removedEarly, removedLate, removedDT, keptNear, keptDT, Date().timeIntervalSince(started)))
    let slug = canceller.name.replacingOccurrences(of: " ", with: "_").replacingOccurrences(of: "+", with: "")
    writeWav(outBoth, to: outDir.appendingPathComponent("\(slug).wav"))
}
