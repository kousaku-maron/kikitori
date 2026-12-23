import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct HTTPRequest: Sendable {
    public var method: String
    public var url: URL
    public var headers: [String: String]
    public var body: Data?
    public var timeout: TimeInterval
    /// A longer answer is not read to its end, and fails.
    public var largestAnswer: Int?

    public init(
        method: String,
        url: URL,
        headers: [String: String] = [:],
        body: Data? = nil,
        timeout: TimeInterval = 30,
        largestAnswer: Int? = nil
    ) {
        self.method = method
        self.url = url
        self.headers = headers
        self.body = body
        self.timeout = timeout
        self.largestAnswer = largestAnswer
    }
}

public struct HTTPResponse: Sendable {
    public var statusCode: Int
    public var headers: [String: String]
    public var body: Data

    public init(statusCode: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.statusCode = statusCode
        self.headers = headers
        self.body = body
    }

    public func header(_ name: String) -> String? {
        headers.first { $0.key.lowercased() == name.lowercased() }?.value
    }
}

public protocol HTTPTransport: Sendable {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse
}

public struct URLSessionTransport: HTTPTransport {
    /// Without a cache: the shared session keeps what it read on disk, and answers from there.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration)
    }()

    public init() {}

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        var urlRequest = URLRequest(url: request.url, timeoutInterval: request.timeout)
        urlRequest.httpMethod = request.method
        for (key, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: key)
        }
        urlRequest.httpBody = request.body

        let (data, response): (Data, URLResponse)
        do {
            #if canImport(FoundationNetworking)
            (data, response) = try await sendLinux(urlRequest)
            #else
            if let largest = request.largestAnswer {
                let (bytes, head) = try await Self.session.bytes(for: urlRequest)
                guard head.expectedContentLength <= Int64(largest) else {
                    bytes.task.cancel()
                    throw R2Error.tooLarge
                }
                var read = Data()
                read.reserveCapacity(max(0, Int(head.expectedContentLength)))
                for try await byte in bytes {
                    guard read.count < largest else {
                        bytes.task.cancel()
                        throw R2Error.tooLarge
                    }
                    read.append(byte)
                }
                (data, response) = (read, head)
            } else {
                (data, response) = try await Self.session.data(for: urlRequest)
            }
            #endif
        } catch let error as URLError {
            let reason = switch error.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed:
                "インターネットにつながっていません"
            case .timedOut:
                "時間切れになりました"
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                "つなぎ先が見つかりません"
            default:
                // The system words the rest in the language of the Mac, so its number stands for it.
                "通信のエラー \(error.code.rawValue)"
            }
            throw R2Error.network(reason)
        }

        if let largest = request.largestAnswer, data.count > largest { throw R2Error.tooLarge }
        guard let http = response as? HTTPURLResponse else {
            throw R2Error.invalidResponse("HTTP 応答ではありません")
        }
        var headers: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            headers[String(describing: key)] = String(describing: value)
        }
        return HTTPResponse(statusCode: http.statusCode, headers: headers, body: data)
    }

    #if canImport(FoundationNetworking)
    private func sendLinux(_ request: URLRequest) async throws -> (Data, URLResponse) {
        try await withCheckedThrowingContinuation { continuation in
            let task = Self.session.dataTask(with: request) { data, response, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if let response {
                    continuation.resume(returning: (data ?? Data(), response))
                } else {
                    continuation.resume(throwing: R2Error.invalidResponse("応答が空でした"))
                }
            }
            task.resume()
        }
    }
    #endif
}
