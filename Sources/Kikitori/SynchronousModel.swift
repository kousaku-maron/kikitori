import CoreML

/// Answers what is asked with `await` by a synchronous prediction. Core ML of macOS 15 to 27 crashes
/// the whole app now and then, in E5RT::AsyncEvent, when an awaited question has another number of
/// rows than the one before, as FluidAudio asks (docs/voice-separation.md).
final class SynchronousModel: MLModel, @unchecked Sendable {
    private let model: MLModel

    init(_ model: MLModel) {
        self.model = model
        super.init()
    }

    override var modelDescription: MLModelDescription { model.modelDescription }
    override var configuration: MLModelConfiguration { model.configuration }

    override func prediction(from input: MLFeatureProvider, options: MLPredictionOptions) throws -> MLFeatureProvider {
        try model.prediction(from: input, options: options)
    }

    override func predictions(from batch: MLBatchProvider, options: MLPredictionOptions) throws -> MLBatchProvider {
        try model.predictions(from: batch, options: options)
    }

    /// What `await prediction(from:options:)` calls.
    override func __prediction(fromFeatures input: MLFeatureProvider, options: MLPredictionOptions,
                               completionHandler: @escaping (MLFeatureProvider?, Error?) -> Void) {
        do {
            completionHandler(try model.prediction(from: input, options: options), nil)
        } catch {
            completionHandler(nil, error)
        }
    }
}
