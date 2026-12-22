import Foundation

/// A speech model to choose from. The raw value is what the settings store, what Groq is asked
/// for, and what transcript.json says, so it never changes. A new model is a new case.
enum TranscriptionModel: String, CaseIterable, Identifiable {
    case whisperTurbo = "whisper-large-v3-turbo"
    case whisper = "whisper-large-v3"
    case haas = "haas-ja-v1.5-int8"

    /// Where the model runs, which decides where the recording goes and what the model needs first.
    enum Provider {
        case groq, thisMac
    }

    /// What a model needs before it can be used. The settings show the way to it below the chosen model.
    enum Need {
        case apiKey, download
    }

    var id: Self { self }

    var provider: Provider {
        switch self {
        case .whisperTurbo, .whisper: .groq
        case .haas: .thisMac
        }
    }

    var need: Need {
        switch provider {
        case .groq: .apiKey
        case .thisMac: .download
        }
    }

    var name: String {
        switch self {
        case .whisperTurbo: "Whisper Large v3 Turbo"
        case .whisper: "Whisper Large v3"
        case .haas: "Haas-ja-v1.5"
        }
    }

    /// How it does in Japanese, and how fast. README.md has the numbers.
    var summary: String {
        switch self {
        case .whisperTurbo: "速く、料金も安い。"
        case .whisper: "Turbo より日本語に正確。料金は高め。"
        case .haas: "日本語専用で、Whisper より正確。無料。"
        }
    }

    /// Haas needs macOS 15, and the Neural Engine.
    var runsHere: Bool {
        switch provider {
        case .groq: return true
        case .thisMac:
            #if arch(arm64)
            if #available(macOS 15, *) { return true }
            #endif
            return false
        }
    }

    /// The models to offer, with the chosen one even if it cannot run here.
    static func choices(chosen: TranscriptionModel) -> [TranscriptionModel] {
        allCases.filter { $0.runsHere || $0 == chosen }
    }
}

extension TranscriptionModel.Provider {
    var title: String {
        switch self {
        case .groq: "Groq"
        case .thisMac: "この Mac"
        }
    }

    /// Says where the recording goes.
    var explanation: String {
        switch self {
        case .groq: "録った音声は、文字起こしのためだけに Groq に送ります。キーは Mac のキーチェーンに保存します。"
        case .thisMac: "音声をどこにも送らず、この Mac の中だけで文字にします。うまくいかないときも、Groq には送りません。"
        }
    }
}

enum TranscriptionSettings {
    static let modelKey = "transcriptionModelID"
    static let defaultModel = TranscriptionModel.whisperTurbo
    static var model: TranscriptionModel {
        UserDefaults.standard.string(forKey: modelKey).flatMap(TranscriptionModel.init) ?? defaultModel
    }

    /// Up to 0.2 the settings held an engine, and Groq's model apart from it. They stay as they
    /// are, so that an older version opened later still does not send a meeting to Groq.
    static let oldEngineKey = "transcriptionEngine"
    static let oldGroqModelKey = "transcriptionModel"

    /// Turns the choice of an older version into a model, once.
    static func carryOver(in defaults: UserDefaults = .standard) {
        guard defaults.string(forKey: modelKey) == nil, !asksForOldEngine else { return }
        let old = defaults.string(forKey: oldEngineKey) == "haas"
            ? .haas : defaults.string(forKey: oldGroqModelKey).flatMap(TranscriptionModel.init)
        if let old { defaults.set(old.rawValue, forKey: modelKey) }
    }

    /// `-transcriptionEngine haas` used to keep a scripted run on this Mac. Ignoring it could send
    /// that recording to Groq.
    private static var asksForOldEngine: Bool { CommandLine.arguments.contains("-\(oldEngineKey)") }

    /// The transcriber to use, or the reason it is unavailable.
    static func makeTranscriber() -> Result<Transcriber, TranscriptionError> {
        if CommandLine.arguments.contains("--fake-transcriber") { return .success(FakeTranscriber()) }
        guard !asksForOldEngine else { return .failure(.oldEngineArgument) }
        let model = model
        switch model.provider {
        case .groq:
            guard let key = APIKeyStore.load(), !key.isEmpty else { return .failure(.missingAPIKey) }
            return .success(GroqTranscriber(apiKey: key, model: model.rawValue))
        case .thisMac:
            guard model.runsHere, #available(macOS 15, *) else { return .failure(.localModelUnsupported) }
            guard HaasModelFolder.current.isInstalled else { return .failure(.missingLocalModel) }
            return .success(HaasTranscriber(engine: HaasEngine(directory: HaasModelFolder.current.installed), terms: TermStore().load().terms))
        }
    }
}
