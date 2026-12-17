import Foundation

/// For a real recording with a live talker: runs the leading cancellers on mic.caf with
/// system.caf as reference, writes the outputs, and prints levels per 10 s window so a
/// scripted session (silent / talk over / talk alone) can be read segment by segment.
func applyToRealRecording(folder: URL, outDir: URL) {
    try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
    let mic = readMono16k(folder.appendingPathComponent("mic.caf"))
    let system = readMono16k(folder.appendingPathComponent("system.caf"))
    let count = min(mic.count, system.count)
    let (micIn, ref) = (Array(mic[0..<count]), Array(system[0..<count]))
    let cancellers: [Canceller] = [
        WebRTCAEC3(aligned: false), WebRTCAEC3(aligned: false, noiseSuppression: true),
        Speex(filterMs: 256, suppress: true, aligned: false),
    ]
    let outputs = cancellers.map { canceller -> [Float] in
        let out = canceller.process(mic: micIn, ref: ref)
        let slug = canceller.name.replacingOccurrences(of: " ", with: "_").replacingOccurrences(of: "+", with: "")
        writeWav(out, to: outDir.appendingPathComponent("\(slug).wav"))
        return out
    }
    writeWav(micIn, to: outDir.appendingPathComponent("mic.wav"))

    let window = Int(rate) * 10
    print("window     system      mic in   " + cancellers.map { $0.name.padding(toLength: 26, withPad: " ", startingAt: 0) }.joined())
    for start in stride(from: 0, to: count - window, by: window) {
        func level(_ x: [Float]) -> String {
            let slice = x[start..<min(start + window, x.count)]
            return String(format: "%6.1f dBFS", db(energy(slice) / Float(slice.count)))
        }
        let row = outputs.map { level($0).padding(toLength: 26, withPad: " ", startingAt: 0) }.joined()
        print(String(format: "%3d-%3d s  ", start / Int(rate), (start + window) / Int(rate)) + level(ref) + "  " + level(micIn) + "  " + row)
    }
    print("outputs in \(outDir.path)")
}
