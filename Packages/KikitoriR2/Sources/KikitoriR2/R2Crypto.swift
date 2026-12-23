import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

/// SHA-256, HMAC-SHA256, and MD5 with CryptoKit on Apple platforms and a pure-Swift FIPS 180-4 /
/// RFC 2104 / RFC 1321 fallback on Linux so the package has zero external dependencies.
public enum R2Crypto {
    public static func sha256(_ data: Data) -> [UInt8] {
        #if canImport(CryptoKit)
        return Array(SHA256.hash(data: data))
        #else
        return pureSHA256(Array(data))
        #endif
    }

    public static func sha256Hex(_ data: Data) -> String {
        hex(sha256(data))
    }

    public static func sha256Hex(_ string: String) -> String {
        sha256Hex(Data(string.utf8))
    }

    public static func hmacSHA256(key: [UInt8], message: [UInt8]) -> [UInt8] {
        #if canImport(CryptoKit)
        let symKey = SymmetricKey(data: key)
        let mac = HMAC<SHA256>.authenticationCode(for: message, using: symKey)
        return Array(mac)
        #else
        return pureHMACSHA256(key: key, message: message)
        #endif
    }

    /// What S3 calls the ETag of a file that was sent in one piece. It protects nothing.
    public static func md5Hex(_ data: Data) -> String {
        #if canImport(CryptoKit)
        return hex(Array(Insecure.MD5.hash(data: data)))
        #else
        return hex(pureMD5(Array(data)))
        #endif
    }

    public static func hex(_ bytes: [UInt8]) -> String {
        let digits: [Character] = ["0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "a", "b", "c", "d", "e", "f"]
        var out = String()
        out.reserveCapacity(bytes.count * 2)
        for byte in bytes {
            out.append(digits[Int(byte >> 4)])
            out.append(digits[Int(byte & 0x0F)])
        }
        return out
    }

    // Exposed internally so tests verify the pure-Swift implementation on macOS too.
    static func pureSHA256(_ input: [UInt8]) -> [UInt8] {
        let k: [UInt32] = [
            0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
            0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
            0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
            0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
            0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
            0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
            0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
            0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
        ]
        var h: [UInt32] = [
            0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
            0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
        ]

        var message = input
        let bitLength = UInt64(input.count) &* 8
        message.append(0x80)
        while (message.count % 64) != 56 {
            message.append(0x00)
        }
        for shift in stride(from: 56, through: 0, by: -8) {
            message.append(UInt8((bitLength >> shift) & 0xFF))
        }

        @inline(__always) func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 { (x >> n) | (x << (32 - n)) }

        var w = [UInt32](repeating: 0, count: 64)
        for chunkStart in stride(from: 0, to: message.count, by: 64) {
            for i in 0..<16 {
                let idx = chunkStart + i * 4
                w[i] = (UInt32(message[idx]) << 24)
                    | (UInt32(message[idx + 1]) << 16)
                    | (UInt32(message[idx + 2]) << 8)
                    | UInt32(message[idx + 3])
            }
            for i in 16..<64 {
                let s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
                let s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
                w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
            }

            var a = h[0], b = h[1], c = h[2], d = h[3]
            var e = h[4], f = h[5], g = h[6], hh = h[7]

            for i in 0..<64 {
                let s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
                let ch = (e & f) ^ ((~e) & g)
                let temp1 = hh &+ s1 &+ ch &+ k[i] &+ w[i]
                let s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
                let maj = (a & b) ^ (a & c) ^ (b & c)
                let temp2 = s0 &+ maj

                hh = g
                g = f
                f = e
                e = d &+ temp1
                d = c
                c = b
                b = a
                a = temp1 &+ temp2
            }

            h[0] = h[0] &+ a; h[1] = h[1] &+ b; h[2] = h[2] &+ c; h[3] = h[3] &+ d
            h[4] = h[4] &+ e; h[5] = h[5] &+ f; h[6] = h[6] &+ g; h[7] = h[7] &+ hh
        }

        var digest = [UInt8]()
        digest.reserveCapacity(32)
        for word in h {
            digest.append(UInt8((word >> 24) & 0xFF))
            digest.append(UInt8((word >> 16) & 0xFF))
            digest.append(UInt8((word >> 8) & 0xFF))
            digest.append(UInt8(word & 0xFF))
        }
        return digest
    }

    static func pureMD5(_ input: [UInt8]) -> [UInt8] {
        let shifts: [[UInt32]] = [[7, 12, 17, 22], [5, 9, 14, 20], [4, 11, 16, 23], [6, 10, 15, 21]]
        let k = (0..<64).map { UInt32(abs(sin(Double($0 + 1))) * 4_294_967_296) }
        var h: [UInt32] = [0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476]

        var message = input
        message.append(0x80)
        while (message.count % 64) != 56 { message.append(0x00) }
        let bitLength = UInt64(input.count) &* 8
        for shift in stride(from: 0, through: 56, by: 8) { message.append(UInt8((bitLength >> shift) & 0xFF)) }

        for chunkStart in stride(from: 0, to: message.count, by: 64) {
            let w = stride(from: chunkStart, to: chunkStart + 64, by: 4).map { i -> UInt32 in
                UInt32(message[i]) | (UInt32(message[i + 1]) << 8) | (UInt32(message[i + 2]) << 16) | (UInt32(message[i + 3]) << 24)
            }
            var a = h[0], b = h[1], c = h[2], d = h[3]
            for i in 0..<64 {
                let mixed: UInt32, word: Int
                switch i / 16 {
                case 0: (mixed, word) = ((b & c) | (~b & d), i)
                case 1: (mixed, word) = ((d & b) | (~d & c), (5 * i + 1) % 16)
                case 2: (mixed, word) = (b ^ c ^ d, (3 * i + 5) % 16)
                default: (mixed, word) = (c ^ (b | ~d), (7 * i) % 16)
                }
                let sum: UInt32 = a &+ mixed &+ k[i] &+ w[word]
                let shift = shifts[i / 16][i % 4]
                a = d; d = c; c = b
                b = b &+ ((sum << shift) | (sum >> (32 - shift)))
            }
            h[0] = h[0] &+ a; h[1] = h[1] &+ b; h[2] = h[2] &+ c; h[3] = h[3] &+ d
        }
        return h.flatMap { word in (0..<4).map { UInt8((word >> (8 * UInt32($0))) & 0xFF) } }
    }

    static func pureHMACSHA256(key: [UInt8], message: [UInt8]) -> [UInt8] {
        let blockSize = 64
        var k = key.count > blockSize ? pureSHA256(key) : key
        if k.count < blockSize {
            k.append(contentsOf: repeatElement(0, count: blockSize - k.count))
        }
        let inner = k.map { $0 ^ 0x36 } + message
        let innerHash = pureSHA256(inner)
        let outer = k.map { $0 ^ 0x5c } + innerHash
        return pureSHA256(outer)
    }
}
