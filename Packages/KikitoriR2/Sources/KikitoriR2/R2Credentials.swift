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

public enum R2TokenKind: String, Codable, Sendable {
    case userToken = "user"
    case accountToken = "account"
    case manualS3 = "manual_s3"

    public var displayName: String {
        switch self {
        case .userToken: "User API トークン"
        case .accountToken: "Account API トークン"
        case .manualS3: "S3 互換キー"
        }
    }
}

public struct R2Account: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

public struct R2Bucket: Codable, Equatable, Identifiable, Sendable {
    public var name: String
    public var location: String?
    public var jurisdiction: String?
    public var creationDate: String?

    public var id: String { name }

    enum CodingKeys: String, CodingKey {
        case name, location, jurisdiction
        case creationDate = "creation_date"
    }

    public init(name: String, location: String? = nil, jurisdiction: String? = nil, creationDate: String? = nil) {
        self.name = name
        self.location = location
        self.jurisdiction = jurisdiction
        self.creationDate = creationDate
    }

    public var resolvedJurisdiction: R2Jurisdiction {
        jurisdiction.flatMap(R2Jurisdiction.init(rawValue:)) ?? .default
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

    /// Derives S3 credentials from a Cloudflare API token ID and raw token value.
    /// Per Cloudflare R2 docs: Access Key ID = token ID, Secret Access Key = SHA-256 hex digest of token.
    public static func deriveS3Credentials(tokenId: String, apiToken: String) -> (accessKeyId: String, secretAccessKey: String) {
        (tokenId.trimmingCharacters(in: .whitespacesAndNewlines), R2Crypto.sha256Hex(apiToken.trimmingCharacters(in: .whitespacesAndNewlines)))
    }
}

/// Result of verifying a Cloudflare API token or manual S3 credentials.
public struct R2ConnectionResult: Equatable, Sendable {
    public var tokenKind: R2TokenKind
    public var tokenId: String?
    public var accounts: [R2Account]
    public var selectedAccount: R2Account?
    public var buckets: [R2Bucket]
    public var selectedBucket: String?
    public var bucketListAvailable: Bool
    public var s3Verified: Bool
    public var warning: String?
    public var derivedAccessKeyId: String?
    public var derivedSecretAccessKey: String?

    public init(
        tokenKind: R2TokenKind,
        tokenId: String? = nil,
        accounts: [R2Account] = [],
        selectedAccount: R2Account? = nil,
        buckets: [R2Bucket] = [],
        selectedBucket: String? = nil,
        bucketListAvailable: Bool = false,
        s3Verified: Bool = false,
        warning: String? = nil,
        derivedAccessKeyId: String? = nil,
        derivedSecretAccessKey: String? = nil
    ) {
        self.tokenKind = tokenKind
        self.tokenId = tokenId
        self.accounts = accounts
        self.selectedAccount = selectedAccount
        self.buckets = buckets
        self.selectedBucket = selectedBucket
        self.bucketListAvailable = bucketListAvailable
        self.s3Verified = s3Verified
        self.warning = warning
        self.derivedAccessKeyId = derivedAccessKeyId
        self.derivedSecretAccessKey = derivedSecretAccessKey
    }
}

/// Errors reported in plain Japanese for users; never include raw secrets or API tokens.
public enum R2Error: Error, Equatable, CustomStringConvertible, Sendable {
    case missingToken
    case missingAccountId
    case missingBucket
    case missingS3Credentials
    case invalidEndpoint
    case invalidToken(reason: String)
    case accountLookupFailed(status: Int)
    case bucketListFailed(status: Int)
    case bucketCreateFailed(status: Int, message: String)
    case s3Unauthorized(status: Int, bucket: String)
    case s3NotFound(key: String)
    case s3Error(status: Int, code: String?)
    case network(String)
    case invalidResponse(String)

    public var description: String {
        switch self {
        case .missingToken:
            "Cloudflare API トークンが未設定です。"
        case .missingAccountId:
            "アカウント ID を自動取得できませんでした。Account ID を入力して再検証してください。"
        case .missingBucket:
            "バケット名を指定するか、新しいバケットを作成してください。"
        case .missingS3Credentials:
            "S3 互換の Access Key ID と Secret Access Key を入力してください。"
        case .invalidEndpoint:
            "エンドポイント URL の形式が正しくありません。"
        case .invalidToken(let reason):
            "API トークンを確認できませんでした（\(reason)）。"
        case .accountLookupFailed(let status):
            "アカウント一覧を取得できませんでした（HTTP \(status)）。トークンに Account Settings: Read 権限がないか、Account ID の入力が必要です。"
        case .bucketListFailed(let status):
            "バケット一覧を取得できませんでした（HTTP \(status)）。Workers R2 Storage の権限を確認するか、バケット名を手で入力してください。"
        case .bucketCreateFailed(let status, let message):
            message.isEmpty ? "バケットを作成できませんでした（HTTP \(status)）。" : "バケットを作成できませんでした（\(message)）。"
        case .s3Unauthorized(let status, let bucket):
            "バケット「\(bucket)」に S3 API でアクセスできませんでした（HTTP \(status)）。トークンの R2 権限と対象バケットを確認してください。"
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
        }
    }
}
