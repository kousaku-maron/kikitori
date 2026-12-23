import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One webhook as HTTP, as Standard Webhooks says, and what the receiver may ask for.
public enum WebhookRequest {
    public static func make(_ message: WebhookMessage, to address: WebhookAddress, at now: Date) -> URLRequest {
        let timestamp = Int(now.timeIntervalSince1970)
        let body = message.body
        var request = URLRequest(url: address.url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(message.id, forHTTPHeaderField: "webhook-id")
        request.setValue(String(timestamp), forHTTPHeaderField: "webhook-timestamp")
        if let key = address.key.flatMap({ try? WebhookKey($0) }) {
            request.setValue(key.signature(id: message.id, timestamp: timestamp, body: body), forHTTPHeaderField: "webhook-signature")
        }
        return request
    }

    /// The seconds or the HTTP date of a Retry-After header.
    public static func retryDate(_ header: String, now: Date) -> Date? {
        let text = header.trimmingCharacters(in: .whitespaces)
        if let seconds = TimeInterval(text) { return seconds >= 0 && seconds.isFinite ? now.addingTimeInterval(seconds) : nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: text)
    }
}
