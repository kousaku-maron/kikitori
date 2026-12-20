import Foundation

/// Configuration file format (`~/.config/kikitori/config.json`). Environment variables override file values.
public struct R2CLIConfig: Codable, Equatable, Sendable {
    public var token: String?
    public var accountId: String?
    public var bucket: String?
    public var accessKeyId: String?
    public var secretAccessKey: String?
    public var jurisdiction: String?
    public var endpoint: String?

    enum CodingKeys: String, CodingKey {
        case token
        case accountId = "account_id"
        case bucket
        case accessKeyId = "access_key_id"
        case secretAccessKey = "secret_access_key"
        case jurisdiction
        case endpoint
    }

    public init(
        token: String? = nil,
        accountId: String? = nil,
        bucket: String? = nil,
        accessKeyId: String? = nil,
        secretAccessKey: String? = nil,
        jurisdiction: String? = nil,
        endpoint: String? = nil
    ) {
        self.token = token
        self.accountId = accountId
        self.bucket = bucket
        self.accessKeyId = accessKeyId
        self.secretAccessKey = secretAccessKey
        self.jurisdiction = jurisdiction
        self.endpoint = endpoint
    }

    public static func defaultConfigURL(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let explicit = environment["KIKITORI_CONFIG"], !explicit.isEmpty {
            return URL(fileURLWithPath: explicit)
        }
        if let xdg = environment["XDG_CONFIG_HOME"], !xdg.isEmpty {
            return URL(fileURLWithPath: xdg).appendingPathComponent("kikitori/config.json")
        }
        let home = environment["HOME"] ?? FileManager.default.homeDirectoryForCurrentUser.path
        return URL(fileURLWithPath: home).appendingPathComponent(".config/kikitori/config.json")
    }

    /// Loads config from file (if present) and merges environment variable overrides.
    public static func load(
        from configURL: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> R2CLIConfig {
        let url = configURL ?? defaultConfigURL(environment: environment)
        let fileConfig: R2CLIConfig
        if let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode(R2CLIConfig.self, from: data) {
            fileConfig = decoded
        } else {
            fileConfig = R2CLIConfig()
        }

        func pick(_ envKey: String, _ fallback: String?) -> String? {
            if let value = environment[envKey]?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                return value
            }
            let cleanFallback = fallback?.trimmingCharacters(in: .whitespacesAndNewlines)
            return cleanFallback?.isEmpty == false ? cleanFallback : nil
        }

        return R2CLIConfig(
            token: pick("KIKITORI_R2_TOKEN", fileConfig.token) ?? pick("CLOUDFLARE_API_TOKEN", nil),
            accountId: pick("KIKITORI_R2_ACCOUNT_ID", fileConfig.accountId),
            bucket: pick("KIKITORI_R2_BUCKET", fileConfig.bucket),
            accessKeyId: pick("KIKITORI_R2_ACCESS_KEY_ID", fileConfig.accessKeyId),
            secretAccessKey: pick("KIKITORI_R2_SECRET_ACCESS_KEY", fileConfig.secretAccessKey),
            jurisdiction: pick("KIKITORI_R2_JURISDICTION", fileConfig.jurisdiction),
            endpoint: pick("KIKITORI_R2_ENDPOINT", fileConfig.endpoint)
        )
    }

    public var resolvedJurisdiction: R2Jurisdiction {
        jurisdiction.flatMap(R2Jurisdiction.init(rawValue:)) ?? .default
    }

    /// Resolves a usable `R2ConnectionConfig`, using either manual S3 keys or a single Cloudflare API token.
    public func resolveConnection(client: CloudflareR2Client, now: Date = Date()) async throws -> (R2ConnectionConfig, R2ConnectionResult) {
        if let accessKeyId, let secretAccessKey {
            let config = R2ConnectionConfig(
                accountId: accountId ?? "",
                bucket: bucket ?? "",
                accessKeyId: accessKeyId,
                secretAccessKey: secretAccessKey,
                jurisdiction: resolvedJurisdiction,
                customEndpoint: endpoint
            )
            let result = try await client.verifyManualS3(config: config, now: now)
            return (config, result)
        }
        guard let token else { throw R2Error.missingToken }
        let result = try await client.verifyAndResolve(
            apiToken: token,
            preferredAccountId: accountId,
            preferredBucket: bucket,
            jurisdiction: resolvedJurisdiction,
            customEndpoint: endpoint,
            now: now
        )
        guard let resolvedAccount = result.selectedAccount else { throw R2Error.missingAccountId }
        guard let resolvedBucket = result.selectedBucket else { throw R2Error.missingBucket }
        guard let accessKey = result.derivedAccessKeyId, let secretKey = result.derivedSecretAccessKey else {
            throw R2Error.invalidToken(reason: "S3 認証情報を導出できませんでした")
        }
        let bucketJurisdiction = result.buckets.first { $0.name == resolvedBucket }?.resolvedJurisdiction ?? resolvedJurisdiction
        let config = R2ConnectionConfig(
            accountId: resolvedAccount.id,
            bucket: resolvedBucket,
            accessKeyId: accessKey,
            secretAccessKey: secretKey,
            jurisdiction: bucketJurisdiction,
            customEndpoint: endpoint
        )
        return (config, result)
    }
}
