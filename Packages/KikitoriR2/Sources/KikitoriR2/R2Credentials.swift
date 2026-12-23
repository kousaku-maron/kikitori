import Foundation

/// Jurisdiction for a Cloudflare R2 bucket, which determines its S3 API endpoint host.
public enum R2Jurisdiction: String, Codable, CaseIterable, Identifiable, Sendable {
    case `default` = "default"
    case eu = "eu"
    case us = "us"
    case fedramp = "fedramp"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .default: "自動"
        case .eu: "EU"
        case .us: "US"
        case .fedramp: "FedRAMP"
        }
    }

    public func endpoint(accountId: String) -> URL? {
        let clean = accountId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        let host = switch self {
        case .default: "\(clean).r2.cloudflarestorage.com"
        case .eu: "\(clean).eu.r2.cloudflarestorage.com"
        case .us: "\(clean).us.r2.cloudflarestorage.com"
        case .fedramp: "\(clean).fedramp.r2.cloudflarestorage.com"
        }
        return URL(string: "https://\(host)")
    }
}

/// Components extracted from a bucket-scoped or bucketless R2 S3 Endpoint URL.
public struct R2ParsedEndpoint: Equatable, Sendable {
    public var baseEndpoint: String
    public var accountId: String
    public var jurisdiction: R2Jurisdiction
    public var bucket: String?

    public init(baseEndpoint: String, accountId: String, jurisdiction: R2Jurisdiction, bucket: String?) {
        self.baseEndpoint = baseEndpoint
        self.accountId = accountId
        self.jurisdiction = jurisdiction
        self.bucket = bucket
    }

    /// Parses an S3 Endpoint URL such as:
    /// - `https://<ACCOUNT_ID>.r2.cloudflarestorage.com/<bucket>`
    /// - `https://<ACCOUNT_ID>.eu.r2.cloudflarestorage.com/<bucket>`
    /// - `https://<ACCOUNT_ID>.r2.cloudflarestorage.com`
    public static func parse(_ raw: String) -> R2ParsedEndpoint? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              !trimmed.contains(where: { $0.isWhitespace || "<>".contains($0) }) else {
            return nil
        }

        let portSuffix: String
        if let port = components.port {
            let isDefault = (scheme == "https" && port == 443) || (scheme == "http" && port == 80)
            portSuffix = isDefault ? "" : ":\(port)"
        } else {
            portSuffix = ""
        }
        let baseEndpoint = "\(scheme)://\(host)\(portSuffix)"

        let (accountId, jurisdiction) = extractAccountAndJurisdiction(from: host)

        let cleanPath = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let bucket: String?
        if cleanPath.isEmpty {
            bucket = nil
        } else {
            let parts = cleanPath.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 1 else { return nil }
            bucket = String(parts[0])
        }

        return R2ParsedEndpoint(
            baseEndpoint: baseEndpoint,
            accountId: accountId,
            jurisdiction: jurisdiction,
            bucket: bucket
        )
    }

    private static func extractAccountAndJurisdiction(from host: String) -> (String, R2Jurisdiction) {
        let suffix = ".r2.cloudflarestorage.com"
        let lower = host.lowercased()
        guard lower.hasSuffix(suffix) else { return ("", .default) }
        let prefix = String(host.dropLast(suffix.count))
        guard !prefix.isEmpty else { return ("", .default) }
        let parts = prefix.split(separator: ".", omittingEmptySubsequences: false)
        if parts.count == 1 {
            return (String(parts[0]), .default)
        }
        if parts.count == 2, let j = R2Jurisdiction(rawValue: String(parts[1]).lowercased()), j != .default {
            return (String(parts[0]), j)
        }
        return ("", .default)
    }
}

/// Complete connection details needed to talk to an R2 bucket over the S3-compatible API.
public struct R2ConnectionConfig: Equatable, Sendable {
    public var accountId: String
    public var bucket: String
    public var accessKeyId: String
    public var secretAccessKey: String
    public var jurisdiction: R2Jurisdiction
    public var customEndpoint: String?

    public init(
        accountId: String,
        bucket: String,
        accessKeyId: String,
        secretAccessKey: String,
        jurisdiction: R2Jurisdiction = .default,
        customEndpoint: String? = nil
    ) {
        self.accountId = accountId.trimmingCharacters(in: .whitespacesAndNewlines)
        self.bucket = bucket.trimmingCharacters(in: .whitespacesAndNewlines)
        self.accessKeyId = accessKeyId.trimmingCharacters(in: .whitespacesAndNewlines)
        self.secretAccessKey = secretAccessKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.jurisdiction = jurisdiction
        let trimmedEndpoint = customEndpoint?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.customEndpoint = trimmedEndpoint?.isEmpty == false ? trimmedEndpoint : nil
    }

    public var endpointURL: URL? {
        if let customEndpoint, let url = URL(string: customEndpoint), url.scheme != nil, url.host != nil {
            return url
        }
        return jurisdiction.endpoint(accountId: accountId)
    }
}

/// Why R2 answered 401 or 403, as far as the code in its answer tells
/// (https://developers.cloudflare.com/r2/api/error-codes/).
public enum R2Refusal: Equatable, Sendable {
    public enum Action: Equatable, Sendable { case read, write, delete }

    /// The key is right, but may not do this with this bucket.
    case notAllowed(Action)
    case unknownKey
    case wrongSecret
    case wrongClock
    case other(code: String?)

    init(code: String?, action: Action) {
        self = switch code {
        case "AccessDenied": .notAllowed(action)
        case "Unauthorized", "InvalidAccessKeyId": .unknownKey
        case "SignatureDoesNotMatch": .wrongSecret
        case "RequestTimeTooSkewed", "ExpiredRequest", "RequestExpired": .wrongClock
        default: .other(code: code)
        }
    }
}

/// Errors reported in plain Japanese for users; never include raw secrets or keys.
public enum R2Error: Error, Equatable, CustomStringConvertible, Sendable {
    case missingAccountId
    case missingBucket
    case missingS3Credentials
    case invalidEndpoint
    case s3Unauthorized(status: Int, bucket: String, reason: R2Refusal = .other(code: nil))
    case s3NotFound(key: String)
    case s3Error(status: Int, code: String?)
    case network(String)
    case invalidResponse(String)
    /// Another Mac has written the object since it was read, so nothing was written.
    case changedMeanwhile
    case tooLarge

    /// Whether it goes away only with another key, or with the same one for another bucket.
    public var isAboutTheKey: Bool {
        guard case .s3Unauthorized(_, _, let reason) = self else { return false }
        return reason != .wrongClock
    }

    public var description: String {
        switch self {
        case .missingAccountId:
            "Account ID を取得できませんでした。S3 Endpoint URL を確認してください。"
        case .missingBucket:
            "バケット名を指定するか、バケット付き S3 Endpoint URL を入力してください。"
        case .missingS3Credentials:
            "Access Key ID と Secret Access Key を入力してください。"
        case .invalidEndpoint:
            "S3 Endpoint URL の形式が正しくありません（例: https://<ACCOUNT_ID>.r2.cloudflarestorage.com/<bucket>）。"
        case .s3Unauthorized(_, _, .notAllowed(.write)):
            "この鍵には書き込みの権限がありません。Object Read & Write のトークンを使ってください。"
        case .s3Unauthorized(_, _, .notAllowed(.delete)):
            "この鍵には削除の権限がありません。Object Read & Write のトークンを使ってください。"
        case .s3Unauthorized(_, let bucket, .notAllowed(.read)):
            "この鍵ではバケット「\(bucket)」を読めません。トークンの対象バケットと、バケット名を確認してください。"
        case .s3Unauthorized(_, _, .unknownKey):
            "R2 がこの鍵を受け付けませんでした。Access Key ID と、トークンの期限が切れていないかを確認してください。"
        case .s3Unauthorized(_, _, .wrongSecret):
            "署名が合いませんでした。Access Key ID と Secret Access Key を、同じトークンのもので入れ直してください。"
        case .s3Unauthorized(_, _, .wrongClock):
            "この Mac の時計がずれているようです。システム設定の「日付と時刻」を確認してください。"
        case .s3Unauthorized(let status, let bucket, .other(let code)):
            "バケット「\(bucket)」に S3 API でアクセスできませんでした（HTTP \(status)\(code.map { " / \($0)" } ?? "")）。トークンの R2 権限と対象バケット、Access Key ID / Secret Access Key を確認してください。"
        case .s3NotFound(let key):
            "R2 にファイルが見つかりません（\(key)）。"
        case .s3Error(let status, let code):
            if let code, !code.isEmpty {
                "R2 でエラーが起きました（HTTP \(status) / \(code)）。"
            } else {
                "R2 でエラーが起きました（HTTP \(status)）。"
            }
        case .network(let message):
            "R2 に通信できませんでした（\(message)）。"
        case .invalidResponse(let message):
            "R2 からの応答を読めませんでした（\(message)）。"
        case .changedMeanwhile:
            "ほかの Mac が同時に書き込んでいます。もう一度同期します。"
        case .tooLarge:
            "R2 のファイルが大きすぎるので、読みませんでした。"
        }
    }
}
