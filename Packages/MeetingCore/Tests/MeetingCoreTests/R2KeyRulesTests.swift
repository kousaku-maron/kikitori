import KikitoriR2
import XCTest
@testable import MeetingCore

/// The examples that the tests of the CLI read too, so that both say the same about the same value.
final class R2KeyRulesTests: XCTestCase {
    private struct Rules: Decodable {
        struct Pasted: Decodable {
            let name: String
            let accessKeyId, secretAccessKey, endpoint, bucket: String?
            let asksForBucket: Bool?
            let mistakes: [String: String]
        }
        let pasted: [Pasted]
    }

    func testTheAppSaysWhatTheExamplesSay() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let rules = try JSONDecoder().decode(Rules.self, from: Data(contentsOf: root.appendingPathComponent("cli/internal/auth/testdata/r2-key-rules.json")))
        XCTAssertGreaterThan(rules.pasted.count, 20)
        let fields: [(String, R2KeyDraft.Field)] = [("accessKeyId", .accessKeyId), ("secretAccessKey", .secretKey), ("endpoint", .endpoint), ("bucket", .bucket)]
        for example in rules.pasted {
            let draft = R2KeyDraft(accessKeyId: Self.filled(example.accessKeyId), secretKey: Self.filled(example.secretAccessKey),
                                   endpoint: Self.filled(example.endpoint), bucket: Self.filled(example.bucket))
            for (name, field) in fields {
                XCTAssertEqual(draft.mistake(in: field).map { "\($0)" }, example.mistakes[name], "\(example.name): \(name)")
            }
            XCTAssertEqual(draft.needsBucket, example.asksForBucket ?? false, example.name)
        }
    }

    private static func filled(_ text: String?) -> String {
        [("{hex32}", String(repeating: "0a", count: 16)), ("{hex64}", String(repeating: "0B", count: 32)),
         ("{cfut}", "cfut_" + String(repeating: "x", count: 48)), ("{cfat}", "cfat_" + String(repeating: "x", count: 48))]
            .reduce(text ?? "") { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }
}
