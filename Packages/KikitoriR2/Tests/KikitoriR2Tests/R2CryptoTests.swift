import Foundation
import XCTest
@testable import KikitoriR2

final class R2CryptoTests: XCTestCase {
    // FIPS 180-4 SHA-256 test vectors.
    func testSHA256MatchesFIPS180Vectors() {
        let cases: [(String, String)] = [
            ("", "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"),
            ("abc", "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"),
            ("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq",
             "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"),
        ]
        for (input, expected) in cases {
            let data = Data(input.utf8)
            XCTAssertEqual(R2Crypto.sha256Hex(data), expected, "platform SHA-256 for '\(input)'")
            XCTAssertEqual(R2Crypto.hex(R2Crypto.pureSHA256(Array(data))), expected, "pure SHA-256 for '\(input)'")
        }
    }

    // RFC 4231 Test Case 2 ("Jefe" / "what do ya want for nothing?").
    func testHMACSHA256MatchesRFC4231Vector() {
        let key = Array("Jefe".utf8)
        let message = Array("what do ya want for nothing?".utf8)
        let expected = "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843"
        XCTAssertEqual(R2Crypto.hex(R2Crypto.hmacSHA256(key: key, message: message)), expected)
        XCTAssertEqual(R2Crypto.hex(R2Crypto.pureHMACSHA256(key: key, message: message)), expected)
    }

    // RFC 4231 Test Case 6: key longer than the 64-byte block size.
    func testHMACSHA256WithLongKeyMatchesPureAndPlatform() {
        let key = [UInt8](repeating: 0xAA, count: 131)
        let message = Array("Test Using Larger Than Block-Size Key - Hash Key First".utf8)
        let expected = "60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54"
        XCTAssertEqual(R2Crypto.hex(R2Crypto.hmacSHA256(key: key, message: message)), expected)
        XCTAssertEqual(R2Crypto.hex(R2Crypto.pureHMACSHA256(key: key, message: message)), expected)
    }

    // RFC 1321 test suite, and the lengths around the end of a block.
    func testMD5MatchesRFC1321Vectors() {
        let cases = [
            ("", "d41d8cd98f00b204e9800998ecf8427e"),
            ("abc", "900150983cd24fb0d6963f7d28e17f72"),
            ("abcdefghijklmnopqrstuvwxyz", "c3fcd3d76192e4007dfb496cca67e13b"),
            (String(repeating: "1234567890", count: 8), "57edf4a22be3c955ac49da2e2107b67a"),
        ]
        for (input, expected) in cases {
            XCTAssertEqual(R2Crypto.md5Hex(Data(input.utf8)), expected, "platform MD5 for '\(input)'")
            XCTAssertEqual(R2Crypto.hex(R2Crypto.pureMD5(Array(input.utf8))), expected, "pure MD5 for '\(input)'")
        }
        for length in 50..<70 {
            let bytes = [UInt8](repeating: 7, count: length)
            XCTAssertEqual(R2Crypto.hex(R2Crypto.pureMD5(bytes)), R2Crypto.md5Hex(Data(bytes)), "\(length) bytes")
        }
    }
}
