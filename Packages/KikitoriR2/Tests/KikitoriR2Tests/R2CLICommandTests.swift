import Foundation
import XCTest
@testable import KikitoriR2

final class R2CLICommandTests: XCTestCase {
    private var objects: [String: Data] = [:]
    private let fixedDate = ISO8601DateFormatter().date(from: "2026-12-20T10:00:00Z")!

    override func setUp() async throws {
        let encoder = R2JSON.makeEncoder(pretty: true)
        let meeting1Date = ISO8601DateFormatter().date(from: "2026-12-18T01:20:00Z")!
        let meeting2Date = ISO8601DateFormatter().date(from: "2026-12-19T02:00:00Z")!

        let index = R2Index(
            updatedAt: fixedDate,
            folders: [R2Folder(id: "f-1", name: "定例")],
            meetings: [
                R2MeetingSummary(
                    id: "20261219-110000",
                    state: "done",
                    startedAt: meeting2Date,
                    title: "設計レビュー",
                    folderId: "f-1",
                    folderName: "定例",
                    participants: ["Participant A"],
                    hasTranscript: true,
                    pass: "final",
                    segmentCount: 2,
                    files: ["meeting.json", "transcript.json", "transcript.md"]
                ),
                R2MeetingSummary(
                    id: "20261218-102000",
                    state: "done",
                    startedAt: meeting1Date,
                    title: "週次定例",
                    folderId: nil,
                    folderName: nil,
                    participants: ["Participant B"],
                    hasTranscript: true,
                    pass: "final",
                    segmentCount: 1,
                    files: ["meeting.json", "transcript.json"]
                ),
            ]
        )

        let record1 = R2MeetingRecord(id: "20261219-110000", state: "done", startedAt: meeting2Date, title: "設計レビュー")
        let transcript1 = R2Transcript(
            meetingId: "20261219-110000",
            pass: "final",
            model: "whisper-large-v3-turbo",
            language: "ja",
            segments: [
                R2TranscriptSegment(speaker: "other", start: 5, end: 9, text: "R2 同期の設計を確認します。", name: "Participant A"),
                R2TranscriptSegment(speaker: "me", start: 10, end: 12, text: "えー", dropped: "filler"),
                R2TranscriptSegment(speaker: "me", start: 13, end: 16, text: "はい、お願いします。"),
            ]
        )

        let record2 = R2MeetingRecord(id: "20261218-102000", state: "done", startedAt: meeting1Date, title: "週次定例")
        let transcript2 = R2Transcript(
            meetingId: "20261218-102000",
            pass: "final",
            model: "whisper-large-v3-turbo",
            language: "ja",
            segments: [
                R2TranscriptSegment(speaker: "other", start: 1, end: 4, text: "先週の進捗を共有します。", name: "Participant B"),
            ]
        )

        objects = [
            "index.json": try encoder.encode(index),
            "meetings/20261219-110000/meeting.json": try encoder.encode(record1),
            "meetings/20261219-110000/transcript.json": try encoder.encode(transcript1),
            "meetings/20261219-110000/transcript.md": Data("# 設計レビュー\n\n**Participant A**: R2 同期の設計を確認します。\n".utf8),
            "meetings/20261218-102000/meeting.json": try encoder.encode(record2),
            "meetings/20261218-102000/transcript.json": try encoder.encode(transcript2),
        ]
    }

    private func makeClient(includeIndex: Bool = true) -> CloudflareR2Client {
        let store = includeIndex ? objects : objects.filter { $0.key != "index.json" }
        let transport = MockHTTPTransport { req in
            let path = req.url.path
            if path.hasSuffix("/user/tokens/verify") {
                return HTTPResponse(statusCode: 200, body: Data(#"{"success":true,"errors":[],"result":{"id":"tok-1","status":"active"}}"#.utf8))
            }
            if path.hasSuffix("/accounts") {
                return HTTPResponse(statusCode: 200, body: Data(#"{"success":true,"errors":[],"result":[{"id":"acct-1","name":"Test"}]}"#.utf8))
            }
            if path.hasSuffix("/accounts/acct-1/r2/buckets") {
                return HTTPResponse(statusCode: 200, body: Data(#"{"success":true,"errors":[],"result":{"buckets":[{"name":"kikitori-meetings","jurisdiction":"default"}]}}"#.utf8))
            }
            if req.url.host == "acct-1.r2.cloudflarestorage.com" {
                if req.url.query?.contains("list-type=2") == true {
                    let contents = store.keys.sorted().map { "<Contents><Key>\($0)</Key><Size>\(store[$0]!.count)</Size></Contents>" }.joined()
                    let xml = "<ListBucketResult><IsTruncated>false</IsTruncated>\(contents)</ListBucketResult>"
                    return HTTPResponse(statusCode: 200, body: Data(xml.utf8))
                }
                let prefix = "/kikitori-meetings/"
                if path.hasPrefix(prefix) {
                    let key = String(path.dropFirst(prefix.count))
                    if let data = store[key] {
                        return HTTPResponse(statusCode: 200, body: data)
                    }
                    return HTTPResponse(statusCode: 404)
                }
            }
            return HTTPResponse(statusCode: 404)
        }
        return CloudflareR2Client(transport: transport)
    }

    func testConfigEnvOverridesFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-cfg-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("config.json")
        try Data(#"{"token":"file-tok","bucket":"file-bucket","account_id":"file-acct"}"#.utf8).write(to: file)

        let loaded = R2CLIConfig.load(from: file, environment: ["KIKITORI_R2_BUCKET": "env-bucket"])
        XCTAssertEqual(loaded.token, "file-tok")
        XCTAssertEqual(loaded.accountId, "file-acct")
        XCTAssertEqual(loaded.bucket, "env-bucket")
    }

    func testVerifyListGetAndSearchCommands() async throws {
        let client = makeClient()
        let env = ["KIKITORI_R2_TOKEN": "tok-cli"]

        let verifyOut = await R2CLICommand.run(arguments: ["verify", "--format", "json"], environment: env, client: client, now: fixedDate)
        XCTAssertEqual(verifyOut.exitCode, 0, verifyOut.stderr)
        XCTAssertTrue(verifyOut.stdout.contains("kikitori-meetings"))

        let foldersOut = await R2CLICommand.run(arguments: ["folders"], environment: env, client: client, now: fixedDate)
        XCTAssertEqual(foldersOut.exitCode, 0)
        XCTAssertTrue(foldersOut.stdout.contains("定例"))

        let listOut = await R2CLICommand.run(arguments: ["list", "--folder", "定例", "--format", "json"], environment: env, client: client, now: fixedDate)
        XCTAssertEqual(listOut.exitCode, 0)
        let listed = try R2JSON.makeDecoder().decode([R2MeetingSummary].self, from: Data(listOut.stdout.utf8))
        XCTAssertEqual(listed.map(\.id), ["20261219-110000"])

        let getJSON = await R2CLICommand.run(arguments: ["get", "20261219-110000", "--format", "json"], environment: env, client: client, now: fixedDate)
        XCTAssertEqual(getJSON.exitCode, 0)
        XCTAssertFalse(getJSON.stdout.contains("えー"), "dropped segments excluded by default")

        let getDropped = await R2CLICommand.run(arguments: ["get", "20261219-110000", "--format", "json", "--include-dropped"], environment: env, client: client, now: fixedDate)
        XCTAssertEqual(getDropped.exitCode, 0)
        XCTAssertTrue(getDropped.stdout.contains("えー"))

        let searchOut = await R2CLICommand.run(arguments: ["search", "R2 同期", "--format", "json"], environment: env, client: client, now: fixedDate)
        XCTAssertEqual(searchOut.exitCode, 0)
        let hits = try R2JSON.makeDecoder().decode([R2SearchHit].self, from: Data(searchOut.stdout.utf8))
        XCTAssertEqual(hits.map(\.meetingId), ["20261219-110000"])
        XCTAssertEqual(hits.first?.snippets.count, 1)

        let titleOnlyOut = await R2CLICommand.run(arguments: ["search", "週次", "--title-only", "--format", "text"], environment: env, client: client, now: fixedDate)
        XCTAssertEqual(titleOnlyOut.exitCode, 0)
        XCTAssertTrue(titleOnlyOut.stdout.contains("20261218-102000"))
    }

    func testListFallsBackWhenIndexIsMissing() async throws {
        let client = makeClient(includeIndex: false)
        let out = await R2CLICommand.run(arguments: ["list", "--format", "json"], environment: ["KIKITORI_R2_TOKEN": "tok-cli"], client: client, now: fixedDate)
        XCTAssertEqual(out.exitCode, 0, out.stderr)
        let items = try R2JSON.makeDecoder().decode([R2MeetingSummary].self, from: Data(out.stdout.utf8))
        XCTAssertEqual(items.map(\.id), ["20261219-110000", "20261218-102000"])
    }
}
