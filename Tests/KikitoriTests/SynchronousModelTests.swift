import CoreML
import ObjectiveC
import os
import XCTest
@testable import Kikitori

/// Core ML now and then crashes in a prediction that it is asked for with `await`
/// (docs/voice-separation.md).
final class SynchronousModelTests: XCTestCase {
    /// Answers with the number it got, and only when asked synchronously.
    private final class Echo: MLModel, @unchecked Sendable {
        struct Refused: Error {}

        override init() { super.init() }
        override func prediction(from input: MLFeatureProvider, options: MLPredictionOptions) throws -> MLFeatureProvider {
            guard let number = input.featureValue(for: "number"), number.int64Value >= 0 else { throw Refused() }
            return try MLDictionaryFeatureProvider(dictionary: ["answer": number])
        }
    }

    func testAnAwaitedQuestionIsAnsweredSynchronouslyAndSoIsItsError() async throws {
        let model = SynchronousModel(Echo())
        let answer = try await model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["number": 7]), options: MLPredictionOptions())
        XCTAssertEqual(answer.featureValue(for: "answer")?.int64Value, 7)
        do {
            _ = try await model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["number": -1]), options: MLPredictionOptions())
            XCTFail("it answered")
        } catch { XCTAssertTrue(error is Echo.Refused, "\(error)") }
    }

    /// Fails when a model of Core ML is awaited without `SynchronousModel`.
    func testTellingVoicesApartAwaitsNoPrediction() async throws {
        let separation = try VoiceSeparation.forTests()
        let model = try VoiceSeparation.load("PldaRho", from: separation.models)
        // Where `await prediction(from:options:)` enters a loaded model. Apple does not document it, so
        // the test first makes sure that it sees one.
        let selector = NSSelectorFromString("submitPredictionRequest:completionHandler:")
        let method = try XCTUnwrap(class_getInstanceMethod(type(of: model), selector))
        let before = method_getImplementation(method)
        typealias Submit = @convention(c) (AnyObject, Selector, AnyObject, AnyObject) -> Void
        let submit = unsafeBitCast(before, to: Submit.self)
        let awaited = OSAllocatedUnfairLock(initialState: 0)
        let watched: @convention(block) (AnyObject, AnyObject, AnyObject) -> Void = { model, request, answer in
            awaited.withLock { $0 += 1 }
            submit(model, selector, request, answer)
        }
        method_setImplementation(method, imp_implementationWithBlock(watched))
        defer { method_setImplementation(method, before) }

        let embedding = try MLMultiArray(shape: [1, 256], dataType: .float32)
        for i in 0..<embedding.count { embedding[i] = 0 }
        _ = try await model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["embeddings": embedding]), options: MLPredictionOptions())
        XCTAssertEqual(awaited.withLock { $0 }, 1, "the test sees nothing")

        let scene = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Packages/MeetingSpeakers/Scenes/turns/other.m4a")
        let voices = try await separation.voices(in: scene, people: 1)
        XCTAssertFalse(voices.isEmpty)
        XCTAssertEqual(awaited.withLock { $0 }, 1)
    }
}
