import Foundation
import KikitoriR2

/// What a receiver can be told about (docs/webhooks.md).
public enum WebhookEvent: String, Codable, CaseIterable, Identifiable {
    case uploaded = "meeting.uploaded"
    case updated = "meeting.updated"
    case moved = "meeting.moved"
    case deleted = "meeting.deleted"
    case transcribed = "meeting.transcribed"

    public var id: Self { self }

    public var name: String {
        switch self {
        case .uploaded: "アップロード完了"
        case .updated: "内容の変更"
        case .moved: "フォルダの移動"
        case .deleted: "会議の削除"
        case .transcribed: "清書完了"
        }
    }

    /// Only what reaches the bucket makes it happen.
    public var needsSync: Bool { self != .transcribed }
}

/// One signal, as Standard Webhooks shapes it. It names a meeting and its folder by their IDs, and says
/// nothing else.
public struct WebhookMessage {
    public let id: String
    let type: String
    let occurredAt: Date
    /// In this order, with null for nil. Nothing in a test.
    let data: KeyValuePairs<String, String?>

    static func makeID() -> String { "msg_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() }

    public static func test(at now: Date) -> WebhookMessage {
        WebhookMessage(id: makeID(), type: "webhook.test", occurredAt: now, data: [:])
    }

    public var body: Data {
        // A string always encodes.
        let fields = data.map { name, value in #""\#(name)":\#(value.map { String(decoding: try! JSONEncoder().encode($0), as: UTF8.self) } ?? "null")"# }
        return Data(#"{"type":"\#(type)","timestamp":"\#(occurredAt.formatted(.iso8601))","data":{\#(fields.joined(separator: ","))}}"#.utf8)
    }
}

/// Why something typed into the settings was not taken. It never repeats what was typed.
public enum WebhookInputError: Error, Equatable, CustomStringConvertible {
    case notAURL, notSecure, alreadyThere, notAKey, wrongKeyLength, notSaved

    public var description: String {
        switch self {
        case .notAURL: "URL の形ではありません。https:// から始まる URL を貼ってください。"
        case .notSecure: "https:// の URL だけを使えます。http:// は、この Mac の中（localhost）だけです。"
        case .alreadyThere: "この URL は、もう登録してあります。"
        case .notAKey: "鍵の形が違います。whsec_ で始まる鍵を、最後まで貼ってください。"
        case .wrongKeyLength: "鍵の長さが違います。whsec_ で始まる鍵を、最後まで貼ってください。"
        case .notSaved: "キーチェーンに保存できませんでした。"
        }
    }
}

/// The key of Standard Webhooks' symmetric signature: `whsec_` and the Base64 of 24 to 64 bytes.
public struct WebhookKey: Equatable {
    static let prefix = "whsec_"
    let bytes: Data

    public init(_ typed: String) throws(WebhookInputError) {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix(Self.prefix) else { throw .notAKey }
        let digits = text.dropFirst(Self.prefix.count).prefix { $0 != "=" }
        // Some receivers leave out the padding.
        let padded = digits + String(repeating: "=", count: (4 - digits.count % 4) % 4)
        guard !digits.isEmpty, text.dropFirst(Self.prefix.count + digits.count).allSatisfy({ $0 == "=" }),
              let bytes = Data(base64Encoded: String(padded)) else { throw .notAKey }
        guard (24...64).contains(bytes.count) else { throw .wrongKeyLength }
        self.bytes = bytes
    }

    public init() { bytes = Data((0..<32).map { _ in .random(in: .min ... .max) }) }

    public var text: String { Self.prefix + bytes.base64EncodedString() }

    public func signature(id: String, timestamp: Int, body: Data) -> String {
        let code = R2Crypto.hmacSHA256(key: Array(bytes), message: Array(Data("\(id).\(timestamp).".utf8) + body))
        return "v1," + Data(code).base64EncodedString()
    }
}

/// Where a webhook goes and what signs it. The URL can be a secret by itself, so both live in the
/// keychain only, and neither shows when this is printed.
public struct WebhookAddress: Codable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    public private(set) var url: URL
    /// `whsec_…`, or nil to send without a signature.
    public private(set) var key: String?

    public init(url typed: String) throws(WebhookInputError) { url = try Self.parse(typed) }

    public mutating func replaceURL(_ typed: String) throws(WebhookInputError) { url = try Self.parse(typed) }
    public mutating func replaceKey(_ new: WebhookKey?) { key = new?.text }

    private static func parse(_ typed: String) throws(WebhookInputError) -> URL {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text, encodingInvalidCharacters: false), let scheme = url.scheme?.lowercased(),
              let host = url.host(percentEncoded: false)?.lowercased(), !host.isEmpty else { throw .notAURL }
        switch scheme {
        case "https": return url
        case "http" where ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host): return url
        case "http": throw .notSecure
        default: throw .notAURL
        }
    }

    /// Enough to tell the receivers apart. The path, the query, and a password stay hidden.
    public var masked: String {
        let host = url.host(percentEncoded: false) ?? ""
        return "\(url.scheme ?? "https")://\(host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host)\(url.port.map { ":\($0)" } ?? "")/••••••"
    }

    public var description: String { "WebhookAddress(••••••)" }
    public var debugDescription: String { description }
}

/// Why a webhook did not arrive. It holds no words of the receiver or of the system, which could
/// name the URL.
public enum WebhookFailure: Codable, Equatable, Error {
    case status(Int)
    case offline, timedOut, unreachable, insecure
    /// The keychain does not give the URL.
    case noAddress
    /// The app was closed for the whole time in which it could have been sent.
    case notRunning

    public var reason: String {
        switch self {
        case .status(410): "送り先が受け取りをやめています（HTTP 410）。"
        case .status(let code) where (300..<400).contains(code): "送り先が別の URL を案内しています（HTTP \(code)）。転送先には送らないので、その URL を登録してください。"
        case .status(let code) where code == 401 || code == 403: "送り先に断られました（HTTP \(code)）。URL と署名の鍵を確かめてください。"
        case .status(404): "送り先が見つかりません（HTTP 404）。URL を確かめてください。"
        case .status(429): "送り先が混み合っています（HTTP 429）。"
        case .status(let code): "送り先がエラーを返しました（HTTP \(code)）。"
        case .offline: "インターネットにつながっていません。"
        case .timedOut: "送り先から返事がありません。"
        case .unreachable: "送り先につながりません。"
        case .insecure: "送り先に安全につながりません。証明書を確かめてください。"
        case .noAddress: "キーチェーンの URL を読めません。URL を入れ直してください。"
        case .notRunning: "アプリが閉じている間に、約1日たちました。"
        }
    }
}

public enum WebhookResult: Equatable {
    case delivered
    case failed(WebhookFailure, retryAfter: Date? = nil)
}
