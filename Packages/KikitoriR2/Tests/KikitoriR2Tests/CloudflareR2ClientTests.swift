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

    func testParseBucketScopedAndBucketlessEndpoints() {
        let scoped = R2ParsedEndpoint.parse("https://0123456789abcdef.r2.cloudflarestorage.com/kikitori-meetings")
        XCTAssertEqual(scoped?.baseEndpoint, "https://0123456789abcdef.r2.cloudflarestorage.com")
        XCTAssertEqual(scoped?.accountId, "0123456789abcdef")
        XCTAssertEqual(scoped?.jurisdiction, .default)
        XCTAssertEqual(scoped?.bucket, "kikitori-meetings")

        let eu = R2ParsedEndpoint.parse("  https://acct-1.eu.r2.cloudflarestorage.com/my-bucket/  ")
        XCTAssertEqual(eu?.baseEndpoint, "https://acct-1.eu.r2.cloudflarestorage.com")
        XCTAssertEqual(eu?.accountId, "acct-1")
        XCTAssertEqual(eu?.jurisdiction, .eu)
        XCTAssertEqual(eu?.bucket, "my-bucket")

        let bucketless = R2ParsedEndpoint.parse("https://acct-2.us.r2.cloudflarestorage.com")
        XCTAssertEqual(bucketless?.baseEndpoint, "https://acct-2.us.r2.cloudflarestorage.com")
        XCTAssertEqual(bucketless?.accountId, "acct-2")
        XCTAssertEqual(bucketless?.jurisdiction, .us)
        XCTAssertNil(bucketless?.bucket)

        let custom = R2ParsedEndpoint.parse("http://127.0.0.1:9000/test-bucket")
        XCTAssertEqual(custom?.baseEndpoint, "http://127.0.0.1:9000")
        XCTAssertEqual(custom?.accountId, "")
        XCTAssertEqual(custom?.bucket, "test-bucket")

        XCTAssertNil(R2ParsedEndpoint.parse(""))
        XCTAssertNil(R2ParsedEndpoint.parse("ftp://acct.r2.cloudflarestorage.com/b"))
        XCTAssertNil(R2ParsedEndpoint.parse("https://acct.r2.cloudflarestorage.com/b/prefix"))
        XCTAssertNil(R2ParsedEndpoint.parse("https://user:pass@acct.r2.cloudflarestorage.com/b"))
    }

    func testVerifyConnectionSendsSignedListObjectsV2WithMaxKeys1() async throws {
        let transport = MockHTTPTransport { req in
            XCTAssertEqual(req.method, "GET")
            XCTAssertEqual(req.url.host, "acct-1.r2.cloudflarestorage.com")
            XCTAssertEqual(req.url.path, "/kikitori-meetings")
            XCTAssertTrue(req.url.query?.contains("list-type=2") == true)
            XCTAssertTrue(req.url.query?.contains("max-keys=1") == true)
            XCTAssertTrue(req.headers["Authorization"]?.hasPrefix("AWS4-HMAC-SHA256 ") == true)
            return HTTPResponse(statusCode: 200, body: Data(self.emptyListXML.utf8))
        }

        let client = CloudflareR2Client(transport: transport)
        let config = R2ConnectionConfig(
            accountId: "acct-1",
            bucket: "kikitori-meetings",
            accessKeyId: "ak",
            secretAccessKey: "sk"
        )
        try await client.verifyConnection(config: config)
        XCTAssertEqual(transport.requests.count, 1)
    }

    func testVerifyConnectionThrowsOnUnauthorized() async {
        let transport = MockHTTPTransport { _ in
            HTTPResponse(statusCode: 403, body: Data("<Error><Code>AccessDenied</Code></Error>".utf8))
        }
        let client = CloudflareR2Client(transport: transport)
        let config = R2ConnectionConfig(
            accountId: "acct-1",
            bucket: "kikitori-meetings",
            accessKeyId: "bad-ak",
            secretAccessKey: "bad-sk"
        )
        do {
            try await client.verifyConnection(config: config)
            XCTFail("expected s3Unauthorized")
        } catch R2Error.s3Unauthorized(let status, let bucket) {
            XCTAssertEqual(status, 403)
            XCTAssertEqual(bucket, "kikitori-meetings")
        } catch {
            XCTFail("unexpected error: \(error)")
        }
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

        let reading = try await client.getObject(config: config, key: "missing.json")
        XCTAssertEqual(reading, .missing)
        try await client.deleteObject(config: config, key: "missing.json")
    }

    private let config = R2ConnectionConfig(accountId: "acct", bucket: "b", accessKeyId: "k", secretAccessKey: "s")

    func testAWriteSaysWhatItMustFindInTheBucket() async throws {
        let transport = MockHTTPTransport { _ in HTTPResponse(statusCode: 200, headers: ["Etag": "\"new\""]) }
        let client = CloudflareR2Client(transport: transport)
        let etag = try await client.putObject(config: config, key: "a", data: Data(), contentType: "text/plain", condition: .has(etag: "old"))
        XCTAssertEqual(etag, "new")
        _ = try await client.putObject(config: config, key: "a", data: Data(), contentType: "text/plain", condition: .isAbsent)
        XCTAssertEqual(transport.requests.map { $0.headers["If-Match"] }, ["\"old\"", nil])
        XCTAssertEqual(transport.requests.map { $0.headers["If-None-Match"] }, [nil, "*"])
        for request in transport.requests {
            XCTAssertTrue(try XCTUnwrap(request.headers["Authorization"]).contains(";if-"), "the condition is signed")
        }
    }

    func testAWriteThatLostTheRaceFailsAsSuch() async throws {
        for (status, code, expected) in [
            (412, "PreconditionFailed", R2Error.changedMeanwhile), (404, "NoSuchKey", .changedMeanwhile),
            (404, "NoSuchBucket", .s3NotFound(key: "a")), (429, "SlowDown", .s3Error(status: 429, code: "SlowDown")),
        ] {
            let client = CloudflareR2Client(transport: MockHTTPTransport { _ in
                HTTPResponse(statusCode: status, body: Data("<Error><Code>\(code)</Code></Error>".utf8))
            })
            do {
                _ = try await client.putObject(config: config, key: "a", data: Data(), contentType: "text/plain", condition: .has(etag: "old"))
                XCTFail("\(status)")
            } catch {
                XCTAssertEqual(error as? R2Error, expected)
            }
        }
    }

    func testAReadTellsUnchangedFromMissingAndFromAMissingBucket() async throws {
        let transport = MockHTTPTransport { $0.headers["If-None-Match"] == "\"known\"" ? HTTPResponse(statusCode: 304)
            : HTTPResponse(statusCode: 200, headers: ["ETag": "W/\"new\""], body: Data("x".utf8)) }
        let client = CloudflareR2Client(transport: transport)
        let unchanged = try await client.getObject(config: config, key: "a", unlessETag: "known")
        XCTAssertEqual(unchanged, .unchanged)
        let found = try await client.getObject(config: config, key: "a")
        XCTAssertEqual(found, .found(R2Object(data: Data("x".utf8), etag: "new")))

        let gone = CloudflareR2Client(transport: MockHTTPTransport { _ in
            HTTPResponse(statusCode: 404, body: Data("<Error><Code>NoSuchBucket</Code></Error>".utf8))
        })
        do {
            _ = try await gone.getObject(config: config, key: "index.json")
            XCTFail("a missing bucket is not an empty one")
        } catch {}
    }

    func testAListIsOnlyAListAndCarriesTheETags() async throws {
        let xml = "<ListBucketResult><IsTruncated>false</IsTruncated><Contents><Key>a</Key><ETag>&quot;e1&quot;</ETag></Contents>"
            + "<Contents><Key>b</Key><ETag>&#34;e2&#34;</ETag></Contents></ListBucketResult>"
        let objects = try await CloudflareR2Client(transport: MockHTTPTransport { _ in HTTPResponse(statusCode: 200, body: Data(xml.utf8)) })
            .listAllObjects(config: config)
        XCTAssertEqual(objects.map(\.etag), ["e1", "e2"])
        do {
            _ = try await CloudflareR2Client(transport: MockHTTPTransport { _ in HTTPResponse(statusCode: 200, body: Data("<html>".utf8)) })
                .listAllObjects(config: config)
            XCTFail("another page is not an empty bucket")
        } catch {}
    }

    func testTheIndexKeepsWhatItDoesNotKnowAndSkipsWhatItCannotRead() throws {
        let json = """
        {"version":1,"updatedAt":"2026-12-23T06:00:00Z","folders":[],"later":{"a":[1,2.5,null,true]},"meetings":[
          {"id":"20261223-140000-a7k2","state":"done","startedAt":"2026-12-23T05:00:00Z","later":"x","etags":{"meeting.json":"e"}},
          {"id":"broken"}, 7]}
        """
        let index = try R2JSON.makeDecoder().decode(R2Index.self, from: Data(json.utf8))
        XCTAssertEqual(index.meetings.map(\.id), ["20261223-140000-a7k2"])
        let again = try XCTUnwrap(JSONValue.parse(R2JSON.makeEncoder(pretty: false).encode(index)))
        XCTAssertEqual(again["later"], JSONValue.parse(Data(#"{"a":[1,2.5,null,true]}"#.utf8)))
        XCTAssertEqual(again["meetings"]?.array?.first?["later"], .string("x"))
    }

    func testOnlySafeNamesAreMeetings() {
        XCTAssertEqual(["20261223-140000-a7k2", "20261223-140000-2", "a"].filter(R2Layout.isMeetingID).count, 3)
        for id in ["", ".", "..", "a/b", "../x", "a.b", "-rf", "あ", "a b", String(repeating: "a", count: 65)] {
            XCTAssertFalse(R2Layout.isMeetingID(id), id)
        }
        XCTAssertNil(R2Layout.meetingFile(key: "meetings/../meeting.json"))
        XCTAssertNil(R2Layout.meetingFile(key: "meetings/a/mic.caf"))
        XCTAssertNil(R2Layout.meetingFile(key: "meetings/a/x/meeting.json"))
        XCTAssertEqual(R2Layout.meetingFile(key: "meetings/a/meeting.json")?.id, "a")
        XCTAssertNil(R2Layout.markedMeeting(key: "deleted/../a.json"))
        XCTAssertEqual(R2Layout.markedMeeting(key: "deleted/a.json"), "a")
    }
}
