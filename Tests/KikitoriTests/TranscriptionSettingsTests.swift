import XCTest
@testable import Kikitori

final class TranscriptionSettingsTests: XCTestCase {
    /// What each older version left behind, by the keys it read.
    func testEveryOlderChoiceMovesToHaas() {
        let suite = "kikitori-model-tests"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        for old in [[:], ["transcriptionEngine": "groq", "transcriptionModel": "whisper-large-v3"], ["transcriptionEngine": "haas"],
                    ["transcriptionModelID": "whisper-large-v3-turbo"], ["transcriptionModelID": "haas-ja-v1.5-int8"]] {
            defaults.removePersistentDomain(forName: suite)
            for (key, value) in old { defaults.set(value, forKey: key) }
            TranscriptionSettings.moveToHaas(in: defaults)
            XCTAssertEqual(defaults.string(forKey: "transcriptionModelID"), "haas-ja-v1.5-int8", "\(old)")
        }
    }
}
