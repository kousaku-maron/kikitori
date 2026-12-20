import Foundation
import XCTest
@testable import KikitoriR2

final class MockHTTPTransport: HTTPTransport, @unchecked Sendable {
    var handler: (HTTPRequest) throws -> HTTPResponse
    private(set) var requests: [HTTPRequest] = []

    init(handler: @escaping (HTTPRequest) throws -> HTTPResponse) {
        self.handler = handler
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        requests.append(request)
        return try handler(request)
    }
}

final class CloudflareR2ClientTests: XCTestCase {
    private let emptyListXML = """
    <?xml version="1.0" encoding="UTF-8"?>
    <ListBucketResult><Name>kikitori-meetings</Name><IsTruncated>false</IsTruncated></ListBucketResult>
    """

    func testUserTokenAutoResolvesAccountBucketsAndVerifiesS3() async throws {
        let transport = MockHTTPTransport { req in
            let path = req.url.path
            if path.hasSuffix("/user/tokens/verify") {
                return HTTPResponse(statusCode: 200, body: Data(#"{"success":true,"errors":[],"result":{"id":"tok-user-1","status":"active"}}"#.utf8))
            }
            if path.hasSuffix("/accounts") {
                return HTTPResponse(statusCode: 200, body: Data(#"{"success":true,"errors":[],"result":[{"id":"acct-1","name":"Main Account"}]}"#.utf8))
            }
            if path.hasSuffix("/accounts/acct-1/r2/buckets") {
                return HTTPResponse(statusCode: 200, body: Data(#"{"success":true,"errors":[],"result":{"buckets":[{"name":"kikitori-meetings","jurisdiction":"default"}]}}"#.utf8))
            }
            if req.url.host == "acct-1.r2.cloudflarestorage.com" {
                XCTAssertNotNil(req.headers["Authorization"])
                return HTTPResponse(statusCode: 200, body: Data(self.emptyListXML.utf8))
            }
            return HTTPResponse(statusCode: 404)
        }

        let client = CloudflareR2Client(transport: transport)
        let result = try await client.verifyAndResolve(apiToken: "cf-tok")

        XCTAssertEqual(result.tokenKind, .userToken)
        XCTAssertEqual(result.tokenId, "tok-user-1")
        XCTAssertEqual(result.selectedAccount?.id, "acct-1")
        XCTAssertEqual(result.selectedAccount?.name, "Main Account")
        XCTAssertEqual(result.selectedBucket, "kikitori-meetings")
        XCTAssertTrue(result.bucketListAvailable)
        XCTAssertTrue(result.s3Verified)
        XCTAssertEqual(result.derivedAccessKeyId, "tok-user-1")
        XCTAssertEqual(result.derivedSecretAccessKey, R2Crypto.sha256Hex("cf-tok"))
        XCTAssertNil(result.warning)
    }

    func testAccountTokenFallsBackToAccountVerifyEndpoint() async throws {
        let transport = MockHTTPTransport { req in
            let path = req.url.path
            if path.hasSuffix("/user/tokens/verify") {
                return HTTPResponse(statusCode: 401, body: Data(#"{"success":false,"errors":[{"code":1000,"message":"Invalid API Token"}]}"#.utf8))
            }
            if path.hasSuffix("/accounts") {
                return HTTPResponse(statusCode: 200, body: Data(#"{"success":true,"errors":[],"result":[{"id":"acct-2","name":"Team"}]}"#.utf8))
            }
            if path.hasSuffix("/accounts/acct-2/tokens/verify") {
                return HTTPResponse(statusCode: 200, body: Data(#"{"success":true,"errors":[],"result":{"id":"tok-acct-2","status":"active"}}"#.utf8))
            }
            if path.hasSuffix("/accounts/acct-2/r2/buckets") {
                return HTTPResponse(statusCode: 200, body: Data(#"{"success":true,"errors":[],"result":{"buckets":[{"name":"logs","jurisdiction":"eu"}]}}"#.utf8))
            }
            if req.url.host == "acct-2.eu.r2.cloudflarestorage.com" {
                return HTTPResponse(statusCode: 200, body: Data(self.emptyListXML.utf8))
            }
            return HTTPResponse(statusCode: 404)
        }

        let client = CloudflareR2Client(transport: transport)
        let result = try await client.verifyAndResolve(apiToken: "acct-tok")

        XCTAssertEqual(result.tokenKind, .accountToken)
        XCTAssertEqual(result.tokenId, "tok-acct-2")
        XCTAssertEqual(result.selectedBucket, "logs")
        XCTAssertTrue(result.s3Verified)
    }

    func testMissingAccountsRequiresManualAccountId() async {
        let transport = MockHTTPTransport { req in
            if req.url.path.hasSuffix("/user/tokens/verify") {
                return HTTPResponse(statusCode: 200, body: Data(#"{"success":true,"errors":[],"result":{"id":"tok-1","status":"active"}}"#.utf8))
            }
            if req.url.path.hasSuffix("/accounts") {
                return HTTPResponse(statusCode: 403, body: Data(#"{"success":false,"errors":[{"code":9109,"message":"Unauthorized"}]}"#.utf8))
            }
            return HTTPResponse(statusCode: 404)
        }

        let client = CloudflareR2Client(transport: transport)
        do {
            _ = try await client.verifyAndResolve(apiToken: "tok")
            XCTFail("expected accountLookupFailed")
        } catch R2Error.accountLookupFailed(let status) {
            XCTAssertEqual(status, 403)
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }

    func testExpiredTokenFailsWithClearReason() async {
        let transport = MockHTTPTransport { req in
            if req.url.path.hasSuffix("/user/tokens/verify") {
                return HTTPResponse(statusCode: 200, body: Data(#"{"success":true,"errors":[],"result":{"id":"tok-1","status":"expired"}}"#.utf8))
            }
            return HTTPResponse(statusCode: 404)
        }

        let client = CloudflareR2Client(transport: transport)
        do {
            _ = try await client.verifyAndResolve(apiToken: "tok")
            XCTFail("expected invalidToken")
        } catch R2Error.invalidToken(let reason) {
            XCTAssertTrue(reason.contains("expired"))
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }

    func testBucketListFailureStillVerifiesPreferredBucketOverS3() async throws {
        let transport = MockHTTPTransport { req in
            let path = req.url.path
            if path.hasSuffix("/user/tokens/verify") {
                return HTTPResponse(statusCode: 200, body: Data(#"{"success":true,"errors":[],"result":{"id":"tok-1","status":"active"}}"#.utf8))
            }
            if path.hasSuffix("/accounts") {
                return HTTPResponse(statusCode: 200, body: Data(#"{"success":true,"errors":[],"result":[{"id":"acct-1","name":"Main"}]}"#.utf8))
            }
            if path.hasSuffix("/accounts/acct-1/r2/buckets") {
                return HTTPResponse(statusCode: 403)
            }
            if req.url.host == "acct-1.r2.cloudflarestorage.com" {
                return HTTPResponse(statusCode: 200, body: Data(self.emptyListXML.utf8))
            }
            return HTTPResponse(statusCode: 404)
        }

        let client = CloudflareR2Client(transport: transport)
        let result = try await client.verifyAndResolve(apiToken: "tok", preferredBucket: "custom-bucket")

        XCTAssertFalse(result.bucketListAvailable)
        XCTAssertEqual(result.selectedBucket, "custom-bucket")
        XCTAssertTrue(result.s3Verified)
        XCTAssertNotNil(result.warning)
    }

    func testCreateBucketSendsJSONPayload() async throws {
        let transport = MockHTTPTransport { req in
            XCTAssertEqual(req.method, "POST")
            XCTAssertEqual(req.url.path, "/client/v4/accounts/acct-1/r2/buckets")
            let body = try XCTUnwrap(req.body)
            let json = try JSONSerialization.jsonObject(with: body) as? [String: String]
            XCTAssertEqual(json?["name"], "kikitori-meetings")
            return HTTPResponse(statusCode: 200, body: Data(#"{"success":true,"errors":[],"result":{"name":"kikitori-meetings","jurisdiction":"default"}}"#.utf8))
        }

        let client = CloudflareR2Client(transport: transport)
        let bucket = try await client.createBucket(name: "kikitori-meetings", accountId: "acct-1", token: "tok")
        XCTAssertEqual(bucket.name, "kikitori-meetings")
    }

    func testListAllObjectsFollowsPaginationAndUnescapesXML() async throws {
        let page1 = """
        <ListBucketResult>
          <IsTruncated>true</IsTruncated>
          <NextContinuationToken>tok&amp;2</NextContinuationToken>
          <Contents><Key>meetings/a/meeting.json</Key><Size>120</Size></Contents>
        </ListBucketResult>
        """
        let page2 = """
        <ListBucketResult>
          <IsTruncated>false</IsTruncated>
          <Contents><Key>meetings/b/transcript.json</Key><Size>450</Size></Contents>
        </ListBucketResult>
        """
        var calls = 0
        let transport = MockHTTPTransport { req in
            calls += 1
            if calls == 1 {
                return HTTPResponse(statusCode: 200, body: Data(page1.utf8))
            }
            XCTAssertTrue(req.url.query?.contains("continuation-token=tok") == true)
            return HTTPResponse(statusCode: 200, body: Data(page2.utf8))
        }

        let client = CloudflareR2Client(transport: transport)
        let config = R2ConnectionConfig(accountId: "acct", bucket: "b", accessKeyId: "k", secretAccessKey: "s")
        let objects = try await client.listAllObjects(config: config, prefix: "meetings/")
        XCTAssertEqual(objects.map(\.key), ["meetings/a/meeting.json", "meetings/b/transcript.json"])
        XCTAssertEqual(objects.map(\.size), [120, 450])
    }

    func testGetAndDeleteTreat404AsAbsentOrDone() async throws {
        let transport = MockHTTPTransport { _ in HTTPResponse(statusCode: 404) }
        let client = CloudflareR2Client(transport: transport)
        let config = R2ConnectionConfig(accountId: "acct", bucket: "b", accessKeyId: "k", secretAccessKey: "s")

        let data = try await client.getObject(config: config, key: "missing.json")
        XCTAssertNil(data)
        try await client.deleteObject(config: config, key: "missing.json")
    }
}
