import Foundation
import MeetingCore

protocol WebhookSending: Sendable {
    func send(_ message: WebhookMessage, to address: WebhookAddress) async -> WebhookResult
}

/// POSTs one webhook as Standard Webhooks says. The receiver's answer counts by its status alone:
/// nothing of its body is kept, shown, or logged, and redirects are not followed.
struct HTTPWebhookSender: WebhookSending {
    /// For the whole attempt, from the connection to the status.
    static let timeout: TimeInterval = 15

    private let session: URLSession
    private let now: @Sendable () -> Date

    init(timeout: TimeInterval = Self.timeout, now: @escaping @Sendable () -> Date = { Date() }) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        // Instead of the versions and the languages of this Mac.
        configuration.httpAdditionalHeaders = ["User-Agent": "kikitori", "Accept-Language": "*"]
        session = URLSession(configuration: configuration)
        self.now = now
    }

    func send(_ message: WebhookMessage, to address: WebhookAddress) async -> WebhookResult {
        do {
            let (body, response) = try await session.bytes(for: WebhookRequest.make(message, to: address, at: now()), delegate: StayingPut())
            // The status is all that counts, so the rest of the answer is not waited for.
            body.task.cancel()
            guard let response = response as? HTTPURLResponse else { return .failed(.unreachable) }
            if (200..<300).contains(response.statusCode) { return .delivered }
            return .failed(.status(response.statusCode),
                           retryAfter: response.value(forHTTPHeaderField: "Retry-After").flatMap { WebhookRequest.retryDate($0, now: now()) })
        } catch {
            return .failed(Self.failure((error as? URLError)?.code))
        }
    }

    /// The code only: the words of a `URLError` can name the URL.
    private static func failure(_ code: URLError.Code?) -> WebhookFailure {
        switch code {
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff, .cannotFindHost, .dnsLookupFailed: .offline
        case .timedOut: .timedOut
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot,
             .serverCertificateNotYetValid, .clientCertificateRejected, .clientCertificateRequired, .appTransportSecurityRequiresSecureConnection: .insecure
        default: .unreachable
        }
    }

    private final class StayingPut: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }
}

/// Where the addresses are, so that tests never touch the login keychain.
protocol WebhookAddressStorage: Sendable {
    func load(_ id: WebhookEndpoint.ID) -> WebhookAddress?
    func save(_ address: WebhookAddress, for id: WebhookEndpoint.ID) -> Bool
    func delete(_ id: WebhookEndpoint.ID)
}

struct KeychainWebhookAddresses: WebhookAddressStorage {
    var service = AppEdition.current.webhookKeychainService

    func load(_ id: WebhookEndpoint.ID) -> WebhookAddress? {
        Keychain.load(id.uuidString, service: service).flatMap { try? JSONDecoder().decode(WebhookAddress.self, from: $0) }
    }

    func save(_ address: WebhookAddress, for id: WebhookEndpoint.ID) -> Bool {
        guard let data = try? JSONEncoder().encode(address) else { return false }
        return Keychain.save(data, for: id.uuidString, service: service)
    }

    func delete(_ id: WebhookEndpoint.ID) { Keychain.delete(id.uuidString, service: service) }
}
