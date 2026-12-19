import XCTest
@testable import Kikitori

final class TranscriptionModelTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "kikitori-model-tests"

    override func setUp() {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    private func carriedOver(engine: String?, groqModel: String?) -> String? {
        defaults.removePersistentDomain(forName: suite)
        defaults.set(engine, forKey: "transcriptionEngine")
        defaults.set(groqModel, forKey: "transcriptionModel")
        TranscriptionSettings.carryOver(in: defaults)
        return defaults.string(forKey: TranscriptionSettings.modelKey)
    }

    func testTheChoiceOfAnOlderVersionIsKept() {
        XCTAssertEqual(carriedOver(engine: "haas", groqModel: nil), "haas-ja-v1.5-int8")
        XCTAssertEqual(carriedOver(engine: "haas", groqModel: "whisper-large-v3"), "haas-ja-v1.5-int8",
                       "a model for Groq must not undo the choice of this Mac")
        XCTAssertEqual(carriedOver(engine: "groq", groqModel: "whisper-large-v3"), "whisper-large-v3")
        XCTAssertEqual(carriedOver(engine: nil, groqModel: "whisper-large-v3-turbo"), "whisper-large-v3-turbo")
        for engine in ["groq", nil] {
            XCTAssertNil(carriedOver(engine: engine, groqModel: nil), "stays at the default")
        }
        XCTAssertEqual(TranscriptionSettings.defaultModel.rawValue, "whisper-large-v3-turbo")
    }

    func testALaterChoiceIsNotUndoneByTheOldOne() {
        defaults.set("haas", forKey: "transcriptionEngine")
        TranscriptionSettings.carryOver(in: defaults)
        defaults.set("whisper-large-v3", forKey: TranscriptionSettings.modelKey)
        TranscriptionSettings.carryOver(in: defaults)
        XCTAssertEqual(defaults.string(forKey: TranscriptionSettings.modelKey), "whisper-large-v3")
        XCTAssertEqual(defaults.string(forKey: "transcriptionEngine"), "haas", "an older version still finds its own setting")
    }

    func testTheModelsOnOffer() {
        let offered = TranscriptionModel.choices(chosen: .whisperTurbo)
        XCTAssertEqual(offered.prefix(2), [.whisperTurbo, .whisper])
        XCTAssertEqual(offered.contains(.haas), TranscriptionModel.haas.runsHere)
        XCTAssertTrue(TranscriptionModel.choices(chosen: .haas).contains(.haas), "the chosen model shows even where it cannot run")
    }

    func testEachModelSaysWhatItNeeds() {
        XCTAssertEqual(TranscriptionModel.whisperTurbo.need, .apiKey)
        XCTAssertEqual(TranscriptionModel.whisper.need, .apiKey)
        XCTAssertEqual(TranscriptionModel.haas.need, .download)
    }

    func testTheModelOnThisMacHasTheNameOfTheTranscripts() {
        XCTAssertEqual(TranscriptionModel.haas.rawValue, HaasModel.name)
    }
}
