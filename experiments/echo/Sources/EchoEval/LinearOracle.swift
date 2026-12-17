import Accelerate

/// Upper bound for any linear canceller: the least-squares FIR from ref to mic,
/// fitted on the very signal it is scored on (non-causal in the sense of hindsight).
struct LinearOracle: Canceller {
    let taps: Int
    var name: String { "linear oracle \(taps * 1000 / Int(rate))ms" }

    func process(mic: [Float], ref: [Float]) -> [Float] {
        let n = min(mic.count, ref.count)
        // Toeplitz normal equations R h = p, with R from ref autocorrelation and p from ref×mic.
        func xcorr(_ a: [Float], _ b: [Float], lag: Int) -> Double {
            var s: Float = 0
            a.withUnsafeBufferPointer { pa in
                b.withUnsafeBufferPointer { pb in
                    vDSP_dotpr(pa.baseAddress!, 1, pb.baseAddress! + lag, 1, &s, vDSP_Length(n - lag))
                }
            }
            return Double(s)
        }
        let r = (0..<taps).map { xcorr(ref, ref, lag: $0) }
        let p = (0..<taps).map { xcorr(ref, mic, lag: $0) }
        var matrix = [Double](repeating: 0, count: taps * taps)
        for i in 0..<taps { for j in 0..<taps { matrix[i * taps + j] = r[abs(i - j)] } }
        for i in 0..<taps { matrix[i * taps + i] += r[0] * 1e-6 }
        var h = p
        var uplo = Int8(UInt8(ascii: "U")), dim = __CLPK_integer(taps), one = __CLPK_integer(1), lda = dim, ldb = dim, info = __CLPK_integer(0)
        dposv_(&uplo, &dim, &one, &matrix, &lda, &h, &ldb, &info)
        guard info == 0 else { fail("dposv failed: \(info)") }
        let hf = h.map(Float.init)
        var estimate = [Float](repeating: 0, count: n)
        let padded = [Float](repeating: 0, count: taps - 1) + ref[0..<n]
        vDSP_conv(padded, 1, Array(hf.reversed()), 1, &estimate, 1, vDSP_Length(n), vDSP_Length(taps))
        return (0..<n).map { mic[$0] - estimate[$0] }
    }
}
