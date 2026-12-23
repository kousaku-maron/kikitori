import Foundation
import KikitoriR2

/// What is pasted to connect a bucket, and what can be told about it without asking R2.
public struct R2KeyDraft: Equatable {
    /// In the order in which Cloudflare shows them after it made a key.
    public enum Field: CaseIterable { case accessKeyId, secretKey, endpoint, bucket }

    public var accessKeyId = ""
    public var secretKey = ""
    public var endpoint = ""
    /// Only for an endpoint without a bucket.
    public var bucket = ""

    public init(accessKeyId: String = "", secretKey: String = "", endpoint: String = "", bucket: String = "") {
        (self.accessKeyId, self.secretKey, self.endpoint, self.bucket) = (accessKeyId, secretKey, endpoint, bucket)
    }

    public subscript(field: Field) -> String {
        get { self[keyPath: Self.path(field)] }
        set { self[keyPath: Self.path(field)] = newValue }
    }

    private static func path(_ field: Field) -> WritableKeyPath<Self, String> {
        switch field {
        case .accessKeyId: \.accessKeyId
        case .secretKey: \.secretKey
        case .endpoint: \.endpoint
        case .bucket: \.bucket
        }
    }

    /// Without the space and the line ends that come along with a copied value. The check drops them too.
    private func value(of field: Field) -> String { self[field].trimmingCharacters(in: .whitespacesAndNewlines) }

    public var parsed: R2ParsedEndpoint? { mistake(in: .endpoint) == nil ? R2ParsedEndpoint.parse(endpoint) : nil }
    public var needsBucket: Bool { parsed.map { $0.bucket == nil } ?? false }

    /// The first field that keeps this from being checked. With a stored key, both keys may stay empty.
    public func firstToCorrect(hasStoredKey: Bool) -> Field? {
        Field.allCases.first { field in
            if mistake(in: field) != nil { return true }
            guard value(of: field).isEmpty else { return false }
            return switch field {
            case .accessKeyId, .secretKey: !(hasStoredKey && value(of: .accessKeyId).isEmpty && value(of: .secretKey).isEmpty)
            case .endpoint: true
            case .bucket: needsBucket
            }
        }
    }

    // MARK: - What was pasted into the wrong place

    public enum Mistake { case tokenValue, secretAsID, idAsSecret, broken, notEndpoint }

    /// Only what is wrong for sure; about the rest R2 is asked. The forms are those of
    /// https://developers.cloudflare.com/fundamentals/api/get-started/token-formats/ and
    /// https://developers.cloudflare.com/r2/api/tokens/: the Secret Access Key is a SHA-256 in hex, and
    /// the Access Key ID is the ID of the token, 32 digits in hex.
    public func mistake(in field: Field) -> Mistake? {
        let value = value(of: field)
        guard !value.isEmpty, field != .bucket || needsBucket else { return nil }
        if field != .endpoint, value.contains(where: \.isWhitespace) { return .broken }
        switch field {
        case .accessKeyId, .secretKey:
            if value.hasPrefix("cfut_") || value.hasPrefix("cfat_") { return .tokenValue }
            // Another server that speaks S3 has keys of its own form.
            if let parsed, parsed.accountId.isEmpty { return nil }
            if field == .accessKeyId { return Self.isHex(value, 64) ? .secretAsID : nil }
            return Self.isHex(value, 32) ? .idAsSecret : nil
        case .endpoint:
            guard R2ParsedEndpoint.parse(value) != nil, let host = URLComponents(string: value)?.host?.lowercased() else { return .notEndpoint }
            // The page itself, and the address at which a bucket is public.
            return host == "dash.cloudflare.com" || host.hasSuffix(".r2.dev") ? .notEndpoint : nil
        case .bucket:
            return nil
        }
    }

    private static func isHex(_ text: String, _ count: Int) -> Bool {
        text.utf8.count == count && text.allSatisfy { $0.isASCII && $0.isHexDigit }
    }
}

extension R2KeyDraft.Mistake {
    /// Never with what was pasted.
    public func text(in field: R2KeyDraft.Field) -> String {
        switch self {
        case .tokenValue: "これは Token value です。\(field == .accessKeyId ? "Access Key ID" : "Secret Access Key") を貼ってください。"
        case .secretAsID: "これは Secret Access Key です。Access Key ID を貼ってください。"
        case .idAsSecret: "これは Access Key ID です。Secret Access Key を貼ってください。"
        case .broken: "途中に空白か改行が入っています。貼り直してください。"
        case .notEndpoint: "この形の URL を貼ってください。\n\(R2KeyDraft.endpointExample)"
        }
    }
}

extension R2KeyDraft {
    public static let endpointExample = "https://<アカウント ID>.r2.cloudflarestorage.com/<バケット名>"
}
