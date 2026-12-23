import XCTest
@testable import KikitoriR2

final class R2RefusalTests: XCTestCase {
    private struct Rules: Decodable {
        struct Refusal: Decodable { let code, means: String }
        let refusals: [Refusal]
    }

    /// The CLI reads the same examples.
    func testTheCodesOfR2MeanWhatTheExamplesSay() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let rules = try JSONDecoder().decode(Rules.self, from: Data(contentsOf: root.appendingPathComponent("cli/internal/auth/testdata/r2-key-rules.json")))
        XCTAssertFalse(rules.refusals.isEmpty)
        for example in rules.refusals {
            let code = example.code.isEmpty ? nil : example.code
            let means = switch R2Refusal(code: code, action: .read) {
            case .notAllowed: "notAllowed"
            case .unknownKey: "unknownKey"
            case .wrongSecret: "wrongSecret"
            case .wrongClock: "wrongClock"
            case .other: "other"
            }
            XCTAssertEqual(means, example.means, example.code)
        }
    }
}
