import CSpeexDSP
import Foundation

/// Removes from `mic` whatever is predictable from `ref` (the system-audio track).
protocol Canceller {
    var name: String { get }
    /// True to receive the reference shifted by the measured bulk delay (minus a margin).
    var aligned: Bool { get }
    func process(mic: [Float], ref: [Float]) -> [Float]
}

extension Canceller {
    var aligned: Bool { true }
}

struct Passthrough: Canceller {
    let name = "none"
    func process(mic: [Float], ref: [Float]) -> [Float] { mic }
}

/// SpeexDSP MDF echo canceller, optionally followed by its residual-echo suppressor.
struct Speex: Canceller {
    let filterMs: Int
    var suppress = false
    var aligned = true
    var name: String { "speex \(filterMs)ms" + (suppress ? " +suppress" : "") + (aligned ? "" : " raw-ref") }

    func process(mic: [Float], ref: [Float]) -> [Float] {
        let frame = Int(rate) / 100  // 10 ms
        let echo = speex_echo_state_init(Int32(frame), Int32(Int(rate) * filterMs / 1000))!
        defer { speex_echo_state_destroy(echo) }
        var sampleRate = Int32(rate)
        speex_echo_ctl(echo, SPEEX_ECHO_SET_SAMPLING_RATE, &sampleRate)

        let pre = speex_preprocess_state_init(Int32(frame), Int32(rate))!
        defer { speex_preprocess_state_destroy(pre) }
        var off: Int32 = 0
        // Speex applies its residual-echo gain inside the denoiser, so suppression needs it on.
        var denoise: Int32 = suppress ? 1 : 0
        speex_preprocess_ctl(pre, SPEEX_PREPROCESS_SET_DENOISE, &denoise)
        speex_preprocess_ctl(pre, SPEEX_PREPROCESS_SET_AGC, &off)
        speex_preprocess_ctl(pre, SPEEX_PREPROCESS_SET_DEREVERB, &off)
        speex_preprocess_ctl(pre, SPEEX_PREPROCESS_SET_ECHO_STATE, UnsafeMutableRawPointer(echo))

        let count = min(mic.count, ref.count) / frame * frame
        var out = [Float](repeating: 0, count: count)
        var m = [Int16](repeating: 0, count: frame), r = m, e = m
        for start in stride(from: 0, to: count, by: frame) {
            for i in 0..<frame {
                m[i] = toInt16(mic[start + i])
                r[i] = toInt16(ref[start + i])
            }
            speex_echo_cancellation(echo, m, r, &e)
            if suppress { speex_preprocess_run(pre, &e) }
            for i in 0..<frame { out[start + i] = Float(e[i]) / 32768 }
        }
        return out
    }
}

private func toInt16(_ x: Float) -> Int16 { Int16(max(-32768, min(32767, (x * 32768).rounded()))) }

/// WebRTC AEC3 through the `webrtc/aec3-offline` CLI (see webrtc/build.sh).
struct WebRTCAEC3: Canceller {
    var aligned = true
    var noiseSuppression = false
    var name: String { "webrtc aec3" + (noiseSuppression ? " +ns" : "") + (aligned ? "" : " raw-ref") }

    static let binary = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("webrtc/aec3-offline")

    func process(mic: [Float], ref: [Float]) -> [Float] {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("echo-eval-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let (refURL, micURL, outURL) = (dir.appendingPathComponent("ref.f32"), dir.appendingPathComponent("mic.f32"),
                                        dir.appendingPathComponent("out.f32"))
        try! ref.withUnsafeBytes { Data($0) }.write(to: refURL)
        try! mic.withUnsafeBytes { Data($0) }.write(to: micURL)
        let process = Process()
        process.executableURL = Self.binary
        process.arguments = [refURL.path, micURL.path, outURL.path, "0"] + (noiseSuppression ? ["ns"] : [])
        do { try process.run() } catch { fail("run \(Self.binary.path): \(error) (build it with webrtc/build.sh)") }
        process.waitUntilExit()
        let data = try! Data(contentsOf: outURL)
        return data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }
}
