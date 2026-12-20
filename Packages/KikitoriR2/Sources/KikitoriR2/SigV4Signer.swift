import Foundation

/// AWS Signature Version 4 (`AWS4-HMAC-SHA256`) signer tailored for S3-compatible APIs such as
/// Cloudflare R2 (`region = "auto"`, `service = "s3"`).
public struct SigV4Signer: Sendable {
    public var accessKeyId: String
    public var secretAccessKey: String
    public var region: String
    public var service: String

    public init(accessKeyId: String, secretAccessKey: String, region: String = "auto", service: String = "s3") {
        self.accessKeyId = accessKeyId
        self.secretAccessKey = secretAccessKey
        self.region = region
        self.service = service
    }

    /// Returns a copy of `headers` with `Host`, `x-amz-date`, `x-amz-content-sha256`, and `Authorization` set.
    public func sign(
        method: String,
        url: URL,
        headers: [String: String] = [:],
        payload: Data = Data(),
        date: Date = Date()
    ) -> [String: String] {
        let (amzDate, dateStamp) = Self.formatTimestamps(date)
        let payloadHash = R2Crypto.sha256Hex(payload)

        var result = headers
        // Normalize existing keys for collision checks.
        let host = Self.hostHeader(for: url)
        result = Self.setting("Host", host, in: result)
        result = Self.setting("x-amz-date", amzDate, in: result)
        result = Self.setting("x-amz-content-sha256", payloadHash, in: result)

        let canonicalHeadersList = result
            .map { (key: $0.key.lowercased(), value: Self.trimHeaderValue($0.value)) }
            .sorted { $0.key < $1.key }

        let canonicalHeaders = canonicalHeadersList.map { "\($0.key):\($0.value)\n" }.joined()
        let signedHeaders = canonicalHeadersList.map(\.key).joined(separator: ";")
        let canonicalURI = Self.canonicalURI(for: url)
        let canonicalQuery = Self.canonicalQueryString(for: url)

        let canonicalRequest = [
            method.uppercased(),
            canonicalURI,
            canonicalQuery,
            canonicalHeaders,
            signedHeaders,
            payloadHash,
        ].joined(separator: "\n")

        let credentialScope = "\(dateStamp)/\(region)/\(service)/aws4_request"
        let stringToSign = [
            "AWS4-HMAC-SHA256",
            amzDate,
            credentialScope,
            R2Crypto.sha256Hex(canonicalRequest),
        ].joined(separator: "\n")

        let signingKey = Self.deriveSigningKey(
            secretKey: secretAccessKey,
            dateStamp: dateStamp,
            region: region,
            service: service
        )
        let signature = R2Crypto.hex(R2Crypto.hmacSHA256(key: signingKey, message: Array(stringToSign.utf8)))
        let authorization = "AWS4-HMAC-SHA256 Credential=\(accessKeyId)/\(credentialScope), SignedHeaders=\(signedHeaders), Signature=\(signature)"
        result = Self.setting("Authorization", authorization, in: result)
        return result
    }

    static func deriveSigningKey(secretKey: String, dateStamp: String, region: String, service: String) -> [UInt8] {
        let kDate = R2Crypto.hmacSHA256(key: Array(("AWS4" + secretKey).utf8), message: Array(dateStamp.utf8))
        let kRegion = R2Crypto.hmacSHA256(key: kDate, message: Array(region.utf8))
        let kService = R2Crypto.hmacSHA256(key: kRegion, message: Array(service.utf8))
        return R2Crypto.hmacSHA256(key: kService, message: Array("aws4_request".utf8))
    }

    static func formatTimestamps(_ date: Date) -> (amzDate: String, dateStamp: String) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let amzDate = formatter.string(from: date)
        return (amzDate, String(amzDate.prefix(8)))
    }

    static func hostHeader(for url: URL) -> String {
        guard let host = url.host else { return "" }
        if let port = url.port {
            let isDefault = (url.scheme?.lowercased() == "https" && port == 443)
                || (url.scheme?.lowercased() == "http" && port == 80)
            return isDefault ? host : "\(host):\(port)"
        }
        return host
    }

    /// RFC 3986 percent-encoding of each path segment for S3 canonical URI.
    static func canonicalURI(for url: URL) -> String {
        // Use URLComponents.percentEncodedPath so already-encoded characters aren't double-encoded.
        let rawPath = url.path
        if rawPath.isEmpty { return "/" }
        let segments = rawPath.split(separator: "/", omittingEmptySubsequences: false).map { segment in
            uriEncode(String(segment))
        }
        var joined = segments.joined(separator: "/")
        if !joined.hasPrefix("/") { joined = "/" + joined }
        return joined
    }

    static func canonicalQueryString(for url: URL) -> String {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = components.queryItems, !items.isEmpty else {
            return ""
        }
        let encoded: [(name: String, value: String)] = items.map { item in
            (name: uriEncode(item.name), value: uriEncode(item.value ?? ""))
        }
        let sorted = encoded.sorted { lhs, rhs in
            if lhs.name == rhs.name { return lhs.value < rhs.value }
            return lhs.name < rhs.name
        }
        return sorted.map { "\($0.name)=\($0.value)" }.joined(separator: "&")
    }

    /// AWS SigV4 URI encoding: unreserved characters A-Z a-z 0-9 - _ . ~ are left literal.
    public static func uriEncode(_ string: String) -> String {
        let hexDigits: [Character] = ["0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "A", "B", "C", "D", "E", "F"]
        var output = String()
        for byte in string.utf8 {
            let isUnreserved = (byte >= 0x41 && byte <= 0x5A) // A-Z
                || (byte >= 0x61 && byte <= 0x7A) // a-z
                || (byte >= 0x30 && byte <= 0x39) // 0-9
                || byte == 0x2D || byte == 0x5F || byte == 0x2E || byte == 0x7E // - _ . ~
            if isUnreserved {
                output.append(Character(UnicodeScalar(byte)))
            } else {
                output.append("%")
                output.append(hexDigits[Int(byte >> 4)])
                output.append(hexDigits[Int(byte & 0x0F)])
            }
        }
        return output
    }

    private static func trimHeaderValue(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        var collapsed = String()
        var lastWasSpace = false
        for ch in trimmed {
            if ch == " " || ch == "\t" {
                if !lastWasSpace {
                    collapsed.append(" ")
                    lastWasSpace = true
                }
            } else {
                collapsed.append(ch)
                lastWasSpace = false
            }
        }
        return collapsed
    }

    private static func setting(_ key: String, _ value: String, in headers: [String: String]) -> [String: String] {
        var copy = headers.filter { $0.key.lowercased() != key.lowercased() }
        copy[key] = value
        return copy
    }
}
