import Foundation
import XCTest
@testable import KikitoriR2

final class SigV4SignerTests: XCTestCase {
    func testDeriveS3CredentialsFromCloudflareToken() {
        let creds = R2ConnectionConfig.deriveS3Credentials(tokenId: " tok-id-1 ", apiToken: " abc ")
        XCTAssertEqual(creds.accessKeyId, "tok-id-1")
        XCTAssertEqual(creds.secretAccessKey, R2Crypto.sha256Hex("abc"))
    }

    func testSignProducesExpectedHeadersAndDeterministicSignature() throws {
        let signer = SigV4Signer(
            accessKeyId: "test-access-key",
            secretAccessKey: "test-secret-key",
            region: "auto",
            service: "s3"
        )
        let date = ISO8601DateFormatter().date(from: "2026-12-20T12:00:00Z")!
        let url = URL(string: "https://acct-1.r2.cloudflarestorage.com/my-bucket/meetings/20261220-120000/meeting.json")!
        let payload = Data(#"{"id":"20261220-120000"}"#.utf8)

        let signed = signer.sign(
            method: "PUT",
            url: url,
            headers: ["Content-Type": "application/json; charset=utf-8"],
            payload: payload,
            date: date
        )

        XCTAssertEqual(signed["Host"], "acct-1.r2.cloudflarestorage.com")
        XCTAssertEqual(signed["x-amz-date"], "20261220T120000Z")
        XCTAssertEqual(signed["x-amz-content-sha256"], R2Crypto.sha256Hex(payload))

        let auth = try XCTUnwrap(signed["Authorization"])
        XCTAssertTrue(auth.hasPrefix("AWS4-HMAC-SHA256 Credential=test-access-key/20261220/auto/s3/aws4_request, "))
        XCTAssertTrue(auth.contains("SignedHeaders=content-type;host;x-amz-content-sha256;x-amz-date, "))

        // Verify independently computed signature.
        let canonicalRequest = [
            "PUT",
            "/my-bucket/meetings/20261220-120000/meeting.json",
            "",
            "content-type:application/json; charset=utf-8",
            "host:acct-1.r2.cloudflarestorage.com",
            "x-amz-content-sha256:\(R2Crypto.sha256Hex(payload))",
            "x-amz-date:20261220T120000Z",
            "",
            "content-type;host;x-amz-content-sha256;x-amz-date",
            R2Crypto.sha256Hex(payload),
        ].joined(separator: "\n")
        let stringToSign = [
            "AWS4-HMAC-SHA256",
            "20261220T120000Z",
            "20261220/auto/s3/aws4_request",
            R2Crypto.sha256Hex(canonicalRequest),
        ].joined(separator: "\n")
        let key = SigV4Signer.deriveSigningKey(secretKey: "test-secret-key", dateStamp: "20261220", region: "auto", service: "s3")
        let expectedSig = R2Crypto.hex(R2Crypto.hmacSHA256(key: key, message: Array(stringToSign.utf8)))
        XCTAssertTrue(auth.hasSuffix("Signature=\(expectedSig)"))
    }

    func testCanonicalQueryStringIsSortedAndEncoded() {
        let url = URL(string: "https://acct.r2.cloudflarestorage.com/bucket?prefix=meetings%2F&max-keys=1&list-type=2")!
        XCTAssertEqual(
            SigV4Signer.canonicalQueryString(for: url),
            "list-type=2&max-keys=1&prefix=meetings%2F"
        )
    }

    func testURIEncodeHandlesUnicodeAndSpaces() {
        XCTAssertEqual(SigV4Signer.uriEncode("a b-c_d.e~f/g"), "a%20b-c_d.e~f%2Fg")
        XCTAssertEqual(SigV4Signer.uriEncode("会議"), "%E4%BC%9A%E8%AD%B0")
    }

    func testJurisdictionEndpoints() {
        XCTAssertEqual(R2Jurisdiction.default.endpoint(accountId: "abc")?.absoluteString, "https://abc.r2.cloudflarestorage.com")
        XCTAssertEqual(R2Jurisdiction.eu.endpoint(accountId: "abc")?.absoluteString, "https://abc.eu.r2.cloudflarestorage.com")
        XCTAssertEqual(R2Jurisdiction.us.endpoint(accountId: "abc")?.absoluteString, "https://abc.us.r2.cloudflarestorage.com")
        XCTAssertEqual(R2Jurisdiction.fedramp.endpoint(accountId: "abc")?.absoluteString, "https://abc.fedramp.r2.cloudflarestorage.com")
    }
}
