import Foundation

public struct R2ObjectSummary: Equatable, Sendable {
    public var key: String
    public var size: Int
    public var lastModified: String?

    public init(key: String, size: Int = 0, lastModified: String? = nil) {
        self.key = key
        self.size = size
        self.lastModified = lastModified
    }
}

public struct R2ListObjectsResult: Equatable, Sendable {
    public var objects: [R2ObjectSummary]
    public var isTruncated: Bool
    public var nextContinuationToken: String?

    public init(objects: [R2ObjectSummary], isTruncated: Bool = false, nextContinuationToken: String? = nil) {
        self.objects = objects
        self.isTruncated = isTruncated
        self.nextContinuationToken = nextContinuationToken
    }
}

/// Client for both Cloudflare's REST API (`api.cloudflare.com/client/v4`, for token verification,
/// account lookup, and bucket list/create) and R2's S3-compatible data plane (SigV4 signed).
public struct CloudflareR2Client: Sendable {
    public static let defaultAPIBaseURL = URL(string: "https://api.cloudflare.com/client/v4")!

    public let transport: HTTPTransport
    public let apiBaseURL: URL

    public init(transport: HTTPTransport = URLSessionTransport(), apiBaseURL: URL = defaultAPIBaseURL) {
        self.transport = transport
        self.apiBaseURL = apiBaseURL
    }

    // MARK: - Token verification & auto-resolution

    /// Resolves Account ID, Token ID, derived S3 credentials, and buckets from a single Cloudflare API token,
    /// then optionally verifies S3 data-plane access against the chosen bucket.
    ///
    /// Supports both:
    /// - User API Tokens (`/user/tokens/verify`)
    /// - Account API Tokens (`/accounts/{account_id}/tokens/verify`, falling back via `/accounts` or `preferredAccountId`)
    public func verifyAndResolve(
        apiToken rawToken: String,
        preferredAccountId: String? = nil,
        preferredBucket: String? = nil,
        jurisdiction: R2Jurisdiction = .default,
        customEndpoint: String? = nil,
        now: Date = Date()
    ) async throws -> R2ConnectionResult {
        let token = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw R2Error.missingToken }

        let manualAccount = preferredAccountId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasManualAccount = manualAccount.map { !$0.isEmpty } ?? false

        var tokenKind: R2TokenKind = .userToken
        var tokenId: String?
        var userVerifyFailure: String?

        // 1. Try User API Token verification first.
        let userVerify = await verifyUserToken(token)
        switch userVerify {
        case .success(let result):
            guard result.status == "active" else {
                throw R2Error.invalidToken(reason: "トークンの状態が \(result.status) です")
            }
            tokenId = result.id
            tokenKind = .userToken
        case .failure(let error):
            // Could be an Account API Token (which returns 401 on /user/tokens/verify).
            if case .invalidToken(let reason) = error {
                userVerifyFailure = reason
            } else {
                throw error
            }
        }

        // 2. Discover accounts (needed for Account ID, and to pick an account when user has multiple).
        let accountsResult = await listAccounts(token: token)
        var accounts: [R2Account] = []
        var accountLookupError: R2Error?
        switch accountsResult {
        case .success(let found):
            accounts = found
        case .failure(let error):
            accountLookupError = error
        }

        let selectedAccount: R2Account?
        if hasManualAccount, let manualId = manualAccount {
            selectedAccount = accounts.first { $0.id == manualId } ?? R2Account(id: manualId, name: manualId)
        } else {
            selectedAccount = accounts.first
        }

        guard let account = selectedAccount else {
            if tokenId == nil {
                throw R2Error.invalidToken(reason: userVerifyFailure ?? "トークンが無効か、Account ID の入力が必要です")
            }
            if let accountLookupError {
                throw accountLookupError
            }
            throw R2Error.missingAccountId
        }

        // 3. If /user/tokens/verify failed, try Account API Token verification with the resolved Account ID.
        if tokenId == nil {
            let accountVerify = await verifyAccountToken(token, accountId: account.id)
            switch accountVerify {
            case .success(let result):
                guard result.status == "active" else {
                    throw R2Error.invalidToken(reason: "トークンの状態が \(result.status) です")
                }
                tokenId = result.id
                tokenKind = .accountToken
            case .failure:
                throw R2Error.invalidToken(reason: userVerifyFailure ?? "User / Account のどちらのトークンとしても確認できませんでした")
            }
        }

        guard let resolvedTokenId = tokenId else {
            throw R2Error.invalidToken(reason: "トークン ID を取得できませんでした")
        }

        let derived = R2ConnectionConfig.deriveS3Credentials(tokenId: resolvedTokenId, apiToken: token)

        // 4. Try listing R2 buckets (optional if user passed a bucket name and token lacks metadata list permission).
        var buckets: [R2Bucket] = []
        var bucketListAvailable = false
        var warnings: [String] = []
        switch await listBuckets(accountId: account.id, token: token) {
        case .success(let found):
            buckets = found
            bucketListAvailable = true
        case .failure(let error):
            warnings.append(error.description)
        }

        // 5. Pick bucket: preferred > first available.
        let cleanPreferredBucket = preferredBucket?.trimmingCharacters(in: .whitespacesAndNewlines)
        let selectedBucket: String?
        if let cleanPreferredBucket, !cleanPreferredBucket.isEmpty {
            selectedBucket = cleanPreferredBucket
        } else {
            selectedBucket = buckets.first?.name
        }

        // 6. Verify S3 data-plane access if a bucket is selected.
        var s3Verified = false
        if let bucket = selectedBucket {
            let effectiveJurisdiction = buckets.first { $0.name == bucket }?.resolvedJurisdiction ?? jurisdiction
            let config = R2ConnectionConfig(
                accountId: account.id,
                bucket: bucket,
                accessKeyId: derived.accessKeyId,
                secretAccessKey: derived.secretAccessKey,
                jurisdiction: effectiveJurisdiction,
                customEndpoint: customEndpoint
            )
            _ = try await listObjectsV2(config: config, prefix: nil, maxKeys: 1, now: now)
            s3Verified = true
        }

        return R2ConnectionResult(
            tokenKind: tokenKind,
            tokenId: resolvedTokenId,
            accounts: accounts,
            selectedAccount: account,
            buckets: buckets,
            selectedBucket: selectedBucket,
            bucketListAvailable: bucketListAvailable,
            s3Verified: s3Verified,
            warning: warnings.isEmpty ? nil : warnings.joined(separator: " "),
            derivedAccessKeyId: derived.accessKeyId,
            derivedSecretAccessKey: derived.secretAccessKey
        )
    }

    /// Verifies manual S3-compatible credentials (Access Key ID + Secret Access Key) against the bucket.
    public func verifyManualS3(config: R2ConnectionConfig, now: Date = Date()) async throws -> R2ConnectionResult {
        guard !config.accountId.isEmpty || config.customEndpoint != nil else { throw R2Error.missingAccountId }
        guard !config.bucket.isEmpty else { throw R2Error.missingBucket }
        guard !config.accessKeyId.isEmpty, !config.secretAccessKey.isEmpty else { throw R2Error.missingS3Credentials }
        guard config.endpointURL != nil else { throw R2Error.invalidEndpoint }

        _ = try await listObjectsV2(config: config, prefix: nil, maxKeys: 1, now: now)
        let account = R2Account(id: config.accountId, name: config.accountId)
        return R2ConnectionResult(
            tokenKind: .manualS3,
            tokenId: nil,
            accounts: config.accountId.isEmpty ? [] : [account],
            selectedAccount: config.accountId.isEmpty ? nil : account,
            buckets: [R2Bucket(name: config.bucket, jurisdiction: config.jurisdiction.rawValue)],
            selectedBucket: config.bucket,
            bucketListAvailable: false,
            s3Verified: true,
            derivedAccessKeyId: config.accessKeyId,
            derivedSecretAccessKey: config.secretAccessKey
        )
    }

    // MARK: - Cloudflare REST API

    public func createBucket(
        name: String,
        accountId: String,
        token: String,
        locationHint: String? = nil
    ) async throws -> R2Bucket {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { throw R2Error.missingBucket }
        let url = apiBaseURL.appendingPathComponent("accounts/\(accountId)/r2/buckets")
        var payload: [String: String] = ["name": cleanName]
        if let locationHint, !locationHint.isEmpty {
            payload["locationHint"] = locationHint
        }
        let body = try JSONSerialization.data(withJSONObject: payload)
        let request = HTTPRequest(
            method: "POST",
            url: url,
            headers: [
                "Authorization": "Bearer \(token)",
                "Content-Type": "application/json",
            ],
            body: body
        )
        let response = try await transport.send(request)
        if let envelope = try? JSONDecoder().decode(CFEnvelope<R2Bucket>.self, from: response.body) {
            if (200..<300).contains(response.statusCode), envelope.success, let bucket = envelope.result {
                return bucket
            }
            let message = envelope.errors.first?.message ?? ""
            throw R2Error.bucketCreateFailed(status: response.statusCode, message: message)
        }
        throw R2Error.bucketCreateFailed(status: response.statusCode, message: "")
    }

    private func verifyUserToken(_ token: String) async -> Result<CFTokenVerifyResult, R2Error> {
        let url = apiBaseURL.appendingPathComponent("user/tokens/verify")
        return await verifyToken(at: url, token: token)
    }

    private func verifyAccountToken(_ token: String, accountId: String) async -> Result<CFTokenVerifyResult, R2Error> {
        let url = apiBaseURL.appendingPathComponent("accounts/\(accountId)/tokens/verify")
        return await verifyToken(at: url, token: token)
    }

    private func verifyToken(at url: URL, token: String) async -> Result<CFTokenVerifyResult, R2Error> {
        do {
            let response = try await transport.send(HTTPRequest(
                method: "GET",
                url: url,
                headers: ["Authorization": "Bearer \(token)"]
            ))
            guard let envelope = try? JSONDecoder().decode(CFEnvelope<CFTokenVerifyResult>.self, from: response.body) else {
                return .failure(.invalidToken(reason: "HTTP \(response.statusCode)"))
            }
            if (200..<300).contains(response.statusCode), envelope.success, let result = envelope.result {
                return .success(result)
            }
            let message = envelope.errors.first?.message ?? "HTTP \(response.statusCode)"
            return .failure(.invalidToken(reason: message))
        } catch let error as R2Error {
            return .failure(error)
        } catch {
            return .failure(.network(error.localizedDescription))
        }
    }

    private func listAccounts(token: String) async -> Result<[R2Account], R2Error> {
        var components = URLComponents(url: apiBaseURL.appendingPathComponent("accounts"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "per_page", value: "50")]
        do {
            let response = try await transport.send(HTTPRequest(
                method: "GET",
                url: components.url!,
                headers: ["Authorization": "Bearer \(token)"]
            ))
            guard (200..<300).contains(response.statusCode),
                  let envelope = try? JSONDecoder().decode(CFEnvelope<[R2Account]>.self, from: response.body),
                  envelope.success, let accounts = envelope.result else {
                return .failure(.accountLookupFailed(status: response.statusCode))
            }
            return .success(accounts)
        } catch let error as R2Error {
            return .failure(error)
        } catch {
            return .failure(.network(error.localizedDescription))
        }
    }

    public func listBuckets(accountId: String, token: String) async -> Result<[R2Bucket], R2Error> {
        let url = apiBaseURL.appendingPathComponent("accounts/\(accountId)/r2/buckets")
        do {
            let response = try await transport.send(HTTPRequest(
                method: "GET",
                url: url,
                headers: ["Authorization": "Bearer \(token)"]
            ))
            guard (200..<300).contains(response.statusCode),
                  let envelope = try? JSONDecoder().decode(CFEnvelope<CFBucketListResult>.self, from: response.body),
                  envelope.success, let list = envelope.result else {
                return .failure(.bucketListFailed(status: response.statusCode))
            }
            return .success(list.buckets)
        } catch let error as R2Error {
            return .failure(error)
        } catch {
            return .failure(.network(error.localizedDescription))
        }
    }

    // MARK: - S3-compatible data plane (SigV4)

    public func putObject(
        config: R2ConnectionConfig,
        key: String,
        data: Data,
        contentType: String,
        now: Date = Date()
    ) async throws {
        let url = try objectURL(config: config, key: key)
        let signer = SigV4Signer(accessKeyId: config.accessKeyId, secretAccessKey: config.secretAccessKey)
        let headers = signer.sign(
            method: "PUT",
            url: url,
            headers: ["Content-Type": contentType],
            payload: data,
            date: now
        )
        let response = try await transport.send(HTTPRequest(method: "PUT", url: url, headers: headers, body: data))
        guard (200..<300).contains(response.statusCode) else {
            throw s3Failure(response: response, bucket: config.bucket, key: key)
        }
    }

    /// Returns `nil` when the object does not exist (HTTP 404).
    public func getObject(
        config: R2ConnectionConfig,
        key: String,
        now: Date = Date()
    ) async throws -> Data? {
        let url = try objectURL(config: config, key: key)
        let signer = SigV4Signer(accessKeyId: config.accessKeyId, secretAccessKey: config.secretAccessKey)
        let headers = signer.sign(method: "GET", url: url, date: now)
        let response = try await transport.send(HTTPRequest(method: "GET", url: url, headers: headers))
        if response.statusCode == 404 { return nil }
        guard (200..<300).contains(response.statusCode) else {
            throw s3Failure(response: response, bucket: config.bucket, key: key)
        }
        return response.body
    }

    /// Deletes an object; HTTP 404 counts as already deleted.
    public func deleteObject(
        config: R2ConnectionConfig,
        key: String,
        now: Date = Date()
    ) async throws {
        let url = try objectURL(config: config, key: key)
        let signer = SigV4Signer(accessKeyId: config.accessKeyId, secretAccessKey: config.secretAccessKey)
        let headers = signer.sign(method: "DELETE", url: url, date: now)
        let response = try await transport.send(HTTPRequest(method: "DELETE", url: url, headers: headers))
        if response.statusCode == 404 { return }
        guard (200..<300).contains(response.statusCode) else {
            throw s3Failure(response: response, bucket: config.bucket, key: key)
        }
    }

    public func listObjectsV2(
        config: R2ConnectionConfig,
        prefix: String? = nil,
        maxKeys: Int? = nil,
        continuationToken: String? = nil,
        now: Date = Date()
    ) async throws -> R2ListObjectsResult {
        guard let base = config.endpointURL else { throw R2Error.invalidEndpoint }
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        components.path = "/" + config.bucket
        var queryItems = [URLQueryItem(name: "list-type", value: "2")]
        if let prefix, !prefix.isEmpty {
            queryItems.append(URLQueryItem(name: "prefix", value: prefix))
        }
        if let maxKeys {
            queryItems.append(URLQueryItem(name: "max-keys", value: String(maxKeys)))
        }
        if let continuationToken, !continuationToken.isEmpty {
            queryItems.append(URLQueryItem(name: "continuation-token", value: continuationToken))
        }
        components.queryItems = queryItems
        guard let url = components.url else { throw R2Error.invalidEndpoint }

        let signer = SigV4Signer(accessKeyId: config.accessKeyId, secretAccessKey: config.secretAccessKey)
        let headers = signer.sign(method: "GET", url: url, date: now)
        let response = try await transport.send(HTTPRequest(method: "GET", url: url, headers: headers))
        guard (200..<300).contains(response.statusCode) else {
            throw s3Failure(response: response, bucket: config.bucket, key: nil)
        }
        return S3XML.parseListObjectsV2(response.body)
    }

    /// Lists all objects matching `prefix`, following S3 continuation tokens.
    public func listAllObjects(
        config: R2ConnectionConfig,
        prefix: String? = nil,
        now: Date = Date()
    ) async throws -> [R2ObjectSummary] {
        var collected: [R2ObjectSummary] = []
        var token: String?
        repeat {
            let page = try await listObjectsV2(config: config, prefix: prefix, continuationToken: token, now: now)
            collected.append(contentsOf: page.objects)
            token = page.isTruncated ? page.nextContinuationToken : nil
        } while token != nil
        return collected
    }

    private func objectURL(config: R2ConnectionConfig, key: String) throws -> URL {
        guard let base = config.endpointURL else { throw R2Error.invalidEndpoint }
        guard !config.bucket.isEmpty else { throw R2Error.missingBucket }
        let trimmedKey = key.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        components.percentEncodedPath = "/" + SigV4Signer.uriEncode(config.bucket) + "/" + trimmedKey
            .split(separator: "/", omittingEmptySubsequences: false)
            .map { SigV4Signer.uriEncode(String($0)) }
            .joined(separator: "/")
        guard let url = components.url else { throw R2Error.invalidEndpoint }
        return url
    }

    private func s3Failure(response: HTTPResponse, bucket: String, key: String?) -> R2Error {
        let code = S3XML.firstTag("Code", in: String(decoding: response.body, as: UTF8.self))
        if response.statusCode == 401 || response.statusCode == 403 {
            return .s3Unauthorized(status: response.statusCode, bucket: bucket)
        }
        if response.statusCode == 404, let key {
            return .s3NotFound(key: key)
        }
        return .s3Error(status: response.statusCode, code: code)
    }
}

// MARK: - Cloudflare API envelopes

private struct CFEnvelope<T: Decodable>: Decodable {
    var success: Bool
    var result: T?
    var errors: [CFAPIError]
}

private struct CFAPIError: Decodable {
    var code: Int?
    var message: String
}

private struct CFTokenVerifyResult: Decodable {
    var id: String
    var status: String
}

private struct CFBucketListResult: Decodable {
    var buckets: [R2Bucket]
}

// MARK: - Minimal S3 XML helper (avoids FoundationXML differences on Linux)

enum S3XML {
    static func parseListObjectsV2(_ data: Data) -> R2ListObjectsResult {
        let xml = String(decoding: data, as: UTF8.self)
        let isTruncated = firstTag("IsTruncated", in: xml)?.lowercased() == "true"
        let nextToken = firstTag("NextContinuationToken", in: xml).map(unescape)
        let objects = allTags("Contents", in: xml).compactMap { block -> R2ObjectSummary? in
            guard let rawKey = firstTag("Key", in: block) else { return nil }
            let size = firstTag("Size", in: block).flatMap(Int.init) ?? 0
            let lastModified = firstTag("LastModified", in: block).map(unescape)
            return R2ObjectSummary(key: unescape(rawKey), size: size, lastModified: lastModified)
        }
        return R2ListObjectsResult(objects: objects, isTruncated: isTruncated, nextContinuationToken: nextToken)
    }

    static func firstTag(_ name: String, in xml: String) -> String? {
        let open = "<\(name)>"
        let close = "</\(name)>"
        guard let start = xml.range(of: open),
              let end = xml.range(of: close, range: start.upperBound..<xml.endIndex) else {
            return nil
        }
        return String(xml[start.upperBound..<end.lowerBound])
    }

    static func allTags(_ name: String, in xml: String) -> [String] {
        let open = "<\(name)>"
        let close = "</\(name)>"
        var results: [String] = []
        var cursor = xml.startIndex
        while let start = xml.range(of: open, range: cursor..<xml.endIndex),
              let end = xml.range(of: close, range: start.upperBound..<xml.endIndex) {
            results.append(String(xml[start.upperBound..<end.lowerBound]))
            cursor = end.upperBound
        }
        return results
    }

    static func unescape(_ string: String) -> String {
        string
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}
