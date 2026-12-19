import Foundation
import Security

protocol Transcriber: Sendable {
    var model: String { get }
    /// Gets ready, or says why it cannot, before a whole meeting depends on it.
    func prepare() async throws
    /// `wordTimes` also asks for the time of every word, which takes Groq longer.
    func transcribe(_ chunk: AudioChunk, wordTimes: Bool) async throws -> WhisperResult
}

extension Transcriber {
    func prepare() async throws {}
}

enum TranscriptionError: Error, CustomStringConvertible {
    case missingAPIKey
    case missingLocalModel
    case localModelUnsupported
    case localModelFailed(String)
    case http(status: Int, body: String)
    case rateLimited(retryAfter: Double?)

    var description: String {
        switch self {
        case .missingAPIKey: "Groq の API キーが未設定です。設定（⌘,）で入れてください。"
        case .missingLocalModel: "この Mac で文字起こしするためのモデルがありません。設定（⌘,）でダウンロードしてください。"
        case .localModelUnsupported: "この Mac での文字起こしには、Apple シリコンと macOS 15 以降が必要です。"
        case .localModelFailed(let reason): "この Mac での文字起こしを始められませんでした（\(reason)）。Groq には送っていません。"
        case .http(let status, let body): "Groq がエラーを返しました（HTTP \(status)）: \(body.prefix(200))"
        case .rateLimited(let retry): "Groq の利用上限に当たりました" + (retry.map { "（\(Int($0)) 秒後に再試行）" } ?? "")
        }
    }
}

/// Groq's OpenAI-compatible transcription endpoint, `verbose_json` for segment and word times.
/// See https://console.groq.com/docs/speech-to-text
struct GroqTranscriber: Transcriber {
    static let endpoint = URL(string: "https://api.groq.com/openai/v1/audio/transcriptions")!
    let apiKey: String
    let model: String
    var language = "ja"

    func transcribe(_ chunk: AudioChunk, wordTimes: Bool) async throws -> WhisperResult {
        for attempt in 0..<4 {
            do {
                return try await request(chunk, wordTimes: wordTimes)
            } catch TranscriptionError.rateLimited(let retryAfter) where attempt < 3 {
                log.error("groq 429; retrying after \(retryAfter ?? 10) s")
                try await Task.sleep(for: .seconds(retryAfter ?? 10))
            } catch let error as URLError where attempt < 3 {
                log.error("groq network error \(error.code.rawValue); retrying")
                try await Task.sleep(for: .seconds(2 << attempt))
            } catch TranscriptionError.http(let status, _) where status >= 500 && attempt < 3 {
                log.error("groq HTTP \(status); retrying")
                try await Task.sleep(for: .seconds(2 << attempt))
            }
        }
        return try await request(chunk, wordTimes: wordTimes)
    }

    private func request(_ chunk: AudioChunk, wordTimes: Bool) async throws -> WhisperResult {
        let boundary = "kikitori-\(UUID().uuidString)"
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        field("model", model)
        field("language", language)
        field("response_format", "verbose_json")
        field("temperature", "0")
        if wordTimes {
            // Asking for words alone would leave the segments out.
            field("timestamp_granularities[]", "segment")
            field("timestamp_granularities[]", "word")
        }
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"chunk.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8))
        body.append(wavData(chunk.samples, sampleRate: Int(AudioChunk.rate)))
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        var request = URLRequest(url: Self.endpoint, timeoutInterval: 120)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await URLSession.shared.upload(for: request, from: body)
        let http = response as! HTTPURLResponse
        RateLimitLog.record(http)
        switch http.statusCode {
        case 200:
            return try JSONDecoder().decode(WhisperResult.self, from: data)
        case 429:
            throw TranscriptionError.rateLimited(retryAfter: (http.value(forHTTPHeaderField: "retry-after")).flatMap(Double.init))
        default:
            throw TranscriptionError.http(status: http.statusCode, body: String(decoding: data, as: UTF8.self))
        }
    }
}

/// Logs Groq's rate-limit headers (never the key) so the real account limits are visible.
enum RateLimitLog {
    static func record(_ response: HTTPURLResponse) {
        let names = ["x-ratelimit-limit-requests", "x-ratelimit-remaining-requests", "x-ratelimit-reset-requests", "retry-after"]
        let values = names.compactMap { name in response.value(forHTTPHeaderField: name).map { "\(name)=\($0)" } }
        log.info("groq \(response.statusCode) \(values.joined(separator: " "), privacy: .public)")
    }
}

/// Test transcriber (`--fake-transcriber`): no network; reports each chunk's time span and level.
struct FakeTranscriber: Transcriber {
    let model = "fake"

    func transcribe(_ chunk: AudioChunk, wordTimes: Bool) async throws -> WhisperResult {
        try await Task.sleep(for: .milliseconds(300))
        let speech = SpeechActivity.speechSeconds(chunk.samples[...])
        let name = chunk.speaker == .me ? "じぶん" : "あいて"
        let text = String(format: "%@ %.0f秒 発話%.0f秒", name, chunk.duration, speech)
        let words = wordTimes ? text.split(separator: " ") : []
        let length = chunk.duration / Double(max(words.count, 1))
        return WhisperResult(
            segments: [WhisperSegment(start: 0, end: chunk.duration, text: text, noSpeechProb: 0, avgLogprob: 0, compressionRatio: 1)],
            words: words.enumerated().map { i, word in
                WhisperWord(word: String(word), start: Double(i) * length, end: Double(i + 1) * length)
            })
    }
}

/// The Groq API key in the login keychain. Never logged.
enum APIKeyStore {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: AppEdition.current.keychainService,
        kSecAttrAccount as String: "api-key",
    ]

    static func load() -> String? {
        var item: CFTypeRef?
        var lookup = query
        lookup[kSecReturnData as String] = true
        guard SecItemCopyMatching(lookup as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Whether a key is saved, without reading it.
    static var exists: Bool { SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess }

    static func save(_ key: String) -> Bool {
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = Data(key.utf8)
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    static func delete() { SecItemDelete(query as CFDictionary) }
}

/// Where the words come from.
enum TranscriptionEngine: String, CaseIterable, Identifiable {
    case groq, haas

    var id: Self { self }

    /// Haas needs macOS 15, and the Neural Engine.
    static var choices: [TranscriptionEngine] { canRunHere ? allCases : [.groq] }

    static var canRunHere: Bool {
        #if arch(arm64)
        if #available(macOS 15, *) { return true }
        #endif
        return false
    }
}

enum TranscriptionSettings {
    static let engineKey = "transcriptionEngine"
    static var engine: TranscriptionEngine {
        get { UserDefaults.standard.string(forKey: engineKey).flatMap(TranscriptionEngine.init) ?? .groq }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: engineKey) }
    }
    static let models = ["whisper-large-v3-turbo", "whisper-large-v3"]
    static let modelKey = "transcriptionModel"
    static var model: String { UserDefaults.standard.string(forKey: modelKey) ?? models[0] }

    /// The transcriber to use, or nil with the reason it is unavailable.
    static func makeTranscriber() -> Result<Transcriber, TranscriptionError> {
        if CommandLine.arguments.contains("--fake-transcriber") { return .success(FakeTranscriber()) }
        switch engine {
        case .groq:
            guard let key = APIKeyStore.load(), !key.isEmpty else { return .failure(.missingAPIKey) }
            return .success(GroqTranscriber(apiKey: key, model: model))
        case .haas:
            guard TranscriptionEngine.canRunHere, #available(macOS 15, *) else { return .failure(.localModelUnsupported) }
            guard HaasModelFolder.current.isInstalled else { return .failure(.missingLocalModel) }
            return .success(HaasTranscriber(engine: HaasEngine(directory: HaasModelFolder.current.installed)))
        }
    }
}
