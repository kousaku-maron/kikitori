import Foundation

public struct R2ObjectSummary: Equatable, Sendable {
    public var key: String
    public var size: Int
    public var lastModified: String?
    public var etag: String?

    public init(key: String, size: Int = 0, lastModified: String? = nil, etag: String? = nil) {
        self.key = key
        self.size = size
        self.lastModified = lastModified
        self.etag = etag
    }
}

/// An object and the version it had when it was read. ETags are kept without their quotes.
public struct R2Object: Equatable, Sendable {
    public var data: Data
    public var etag: String

    public init(data: Data, etag: String) {
        self.data = data
        self.etag = etag
    }
}

public enum R2Reading: Equatable, Sendable {
    case missing
    /// It still has the ETag that the caller knows.
    case unchanged
    case found(R2Object)
}

/// What must hold in the bucket for a write to take place. Otherwise it fails with
/// `R2Error.changedMeanwhile`, and the bucket stays as it is.
public enum R2WriteCondition: Equatable, Sendable {
    case isAbsent
    case has(etag: String)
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

/// Client for Cloudflare R2's S3-compatible data plane signed with AWS SigV4.
/// Uses bucket-scoped R2 API tokens only (Access Key ID + Secret Access Key).
public struct CloudflareR2Client: Sendable {
    public let transport: HTTPTransport

    public init(transport: HTTPTransport = URLSessionTransport()) {
        self.transport = transport
    }

    /// Verifies that the key can do all that the sync does: list, write, read, and delete.
    public func verifyConnection(config: R2ConnectionConfig, now: Date = Date()) async throws {
        guard config.endpointURL != nil else { throw R2Error.invalidEndpoint }
        guard !config.bucket.isEmpty else { throw R2Error.missingBucket }
        guard !config.accessKeyId.isEmpty, !config.secretAccessKey.isEmpty else { throw R2Error.missingS3Credentials }
        _ = try await listObjectsV2(config: config, prefix: nil, maxKeys: 1, now: now)
        try await verifyWriting(config: config, now: now)
    }

    /// A key that may only read lists the bucket too, so this writes an object of its own and deletes it.
    private func verifyWriting(config: R2ConnectionConfig, now: Date) async throws {
        let key = R2Layout.makeCheckKey()
        do {
            do {
                _ = try await putObject(config: config, key: key, data: R2Layout.checkData, contentType: "text/plain; charset=utf-8",
                                        condition: .isAbsent, now: now)
            } catch R2Error.changedMeanwhile {
                // Nobody else has this key: the system sent the request again after a lost answer.
            }
            guard case .found(let object) = try await getObject(config: config, key: key, now: now), object.data == R2Layout.checkData else {
                throw R2Error.invalidResponse("書いた確認用のファイルを読めません")
            }
        } catch {
            // It may be there even when no answer came.
            try? await deleteObject(config: config, key: key, now: now)
            throw error
        }
        try await deleteObject(config: config, key: key, now: now)
    }

    // MARK: - S3-compatible data plane (SigV4)

    /// Returns the ETag of what was written.
    public func putObject(
        config: R2ConnectionConfig,
        key: String,
        data: Data,
        contentType: String,
        condition: R2WriteCondition,
        now: Date = Date()
    ) async throws -> String {
        let url = try objectURL(config: config, key: key)
        let signer = SigV4Signer(accessKeyId: config.accessKeyId, secretAccessKey: config.secretAccessKey)
        let headers = signer.sign(
            method: "PUT",
            url: url,
            headers: ["Content-Type": contentType].merging(Self.headers(of: condition)) { $1 },
            payload: data,
            date: now
        )
        let response = try await transport.send(HTTPRequest(method: "PUT", url: url, headers: headers, body: data))
        if response.statusCode == 412 { throw R2Error.changedMeanwhile }
        // The object to replace is gone.
        if case .has = condition, isMissingObject(response) { throw R2Error.changedMeanwhile }
        guard (200..<300).contains(response.statusCode) else {
            throw s3Failure(response: response, to: .write, bucket: config.bucket, key: key)
        }
        return try Self.etag(of: response)
    }

    private static func headers(of condition: R2WriteCondition) -> [String: String] {
        switch condition {
        case .isAbsent: ["If-None-Match": "*"]
        case .has(let etag): ["If-Match": "\"\(etag)\""]
        }
    }

    private static func etag(of response: HTTPResponse) throws -> String {
        guard let etag = response.header("ETag").flatMap(S3XML.bareETag) else { throw R2Error.invalidResponse("ETag がありません") }
        return etag
    }

    public func getObject(
        config: R2ConnectionConfig,
        key: String,
        unlessETag known: String? = nil,
        largest: Int = R2Layout.largestFile,
        now: Date = Date()
    ) async throws -> R2Reading {
        let url = try objectURL(config: config, key: key)
        let signer = SigV4Signer(accessKeyId: config.accessKeyId, secretAccessKey: config.secretAccessKey)
        var headers = signer.sign(method: "GET", url: url, headers: known.map { ["If-None-Match": "\"\($0)\""] } ?? [:], date: now)
        // Not signed, since a proxy may change it.
        headers["Accept-Encoding"] = "identity"
        let response = try await transport.send(HTTPRequest(method: "GET", url: url, headers: headers, largestAnswer: largest))
        if response.statusCode == 304, known != nil { return .unchanged }
        if isMissingObject(response) { return .missing }
        guard (200..<300).contains(response.statusCode) else {
            throw s3Failure(response: response, to: .read, bucket: config.bucket, key: key)
        }
        return .found(R2Object(data: response.body, etag: try Self.etag(of: response)))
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
            throw s3Failure(response: response, to: .delete, bucket: config.bucket, key: key)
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
            throw s3Failure(response: response, to: .read, bucket: config.bucket, key: nil)
        }
        guard response.body.range(of: Data("<ListBucketResult".utf8)) != nil else { throw R2Error.invalidResponse("一覧ではありません") }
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

    /// A bucket that is missing must not look like an empty one.
    private func isMissingObject(_ response: HTTPResponse) -> Bool {
        response.statusCode == 404 && S3XML.errorCode(in: response.body) != "NoSuchBucket"
    }

    private func s3Failure(response: HTTPResponse, to action: R2Refusal.Action, bucket: String, key: String?) -> R2Error {
        let code = S3XML.errorCode(in: response.body)
        if response.statusCode == 401 || response.statusCode == 403 {
            return .s3Unauthorized(status: response.statusCode, bucket: bucket, reason: R2Refusal(code: code, action: action))
        }
        if response.statusCode == 404, let key {
            return .s3NotFound(key: key)
        }
        return .s3Error(status: response.statusCode, code: code)
    }
}

// MARK: - Minimal S3 XML helper

enum S3XML {
    static func parseListObjectsV2(_ data: Data) -> R2ListObjectsResult {
        let xml = String(decoding: data, as: UTF8.self)
        let isTruncated = firstTag("IsTruncated", in: xml)?.lowercased() == "true"
        let nextToken = firstTag("NextContinuationToken", in: xml).map(unescape)
        let objects = allTags("Contents", in: xml).compactMap { block -> R2ObjectSummary? in
            guard let rawKey = firstTag("Key", in: block) else { return nil }
            let size = firstTag("Size", in: block).flatMap(Int.init) ?? 0
            let lastModified = firstTag("LastModified", in: block).map(unescape)
            return R2ObjectSummary(key: unescape(rawKey), size: size, lastModified: lastModified,
                                   etag: firstTag("ETag", in: block).map(unescape).flatMap(bareETag))
        }
        return R2ListObjectsResult(objects: objects, isTruncated: isTruncated, nextContinuationToken: nextToken)
    }

    /// Without the quotes, which some servers leave out in lists, and without the mark that Cloudflare
    /// puts on an answer it compressed: the object behind it still has the strong one.
    static func bareETag(_ raw: String) -> String? {
        let bare = (raw.hasPrefix("W/") ? String(raw.dropFirst(2)) : raw).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        return bare.isEmpty ? nil : bare
    }

    /// The `Code` of an error. It is shown and logged, so anything that is not one word of letters, as
    /// from a server that is not R2, is left out.
    static func errorCode(in body: Data) -> String? {
        guard let code = firstTag("Code", in: String(decoding: body, as: UTF8.self)), (1...40).contains(code.utf8.count),
              code.utf8.allSatisfy({ (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0) }) else { return nil }
        return code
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
            .replacingOccurrences(of: "&#34;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}
