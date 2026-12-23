import Foundation
import Network
@testable import Kikitori

/// An HTTP server on this Mac's loopback, for tests: a receiver of webhooks, or a bucket.
final class LocalServer: @unchecked Sendable {
    struct Request: Sendable {
        var method = "", path = "", query = ""
        var headers: [String: String] = [:]
        var body = Data()
        let arrived = Date()
    }

    struct Response: Sendable {
        var status = 200
        var headers: [String: String] = [:]
        var body = Data()
        /// Before the status goes out.
        var delay: TimeInterval = 0
        /// Closes the connection without an answer.
        var isLost = false
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "test.server")
    /// Answers may take long, as when they run the CLI against another server.
    private let answers = DispatchQueue(label: "test.server.answers", attributes: .concurrent)
    private let lock = NSLock()
    private var seen: [Request] = []
    private let answer: @Sendable (Request) -> Response

    var requests: [Request] { lock.withLock { seen } }
    var port: UInt16 { listener.port!.rawValue }
    func url(_ path: String) -> String { "http://127.0.0.1:\(port)\(path)" }

    init(answer: @escaping @Sendable (Request) -> Response = { _ in Response() }) throws {
        self.answer = answer
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return connection.cancel() }
            connection.start(queue: queue)
            read(connection, Data())
        }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success else { throw POSIXError(.EADDRNOTAVAIL) }
    }

    deinit { listener.cancel() }
    func stop() { listener.cancel() }

    private func read(_ connection: NWConnection, _ old: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [self] data, _, isComplete, error in
            let received = old + (data ?? Data())
            guard let request = Self.parse(received) else {
                if isComplete || error != nil { connection.cancel() } else { read(connection, received) }
                return
            }
            lock.withLock { seen.append(request) }
            answers.async { [self] in
                let response = answer(request)
                if response.delay > 0 { Thread.sleep(forTimeInterval: response.delay) }
                if response.isLost { return connection.cancel() }
                var head = "HTTP/1.1 \(response.status) Status\r\nContent-Length: \(response.body.count)\r\nConnection: close\r\n"
                for (name, value) in response.headers { head += "\(name): \(value)\r\n" }
                connection.send(content: Data((head + "\r\n").utf8) + response.body, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
    }

    private static func parse(_ data: Data) -> Request? {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let lines = String(decoding: data[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let start = lines[0].components(separatedBy: " ")
        let target = start[1].split(separator: "?", maxSplits: 1).map(String.init)
        var request = Request()
        (request.method, request.path, request.query) = (start[0], target[0].removingPercentEncoding ?? target[0], target.count > 1 ? target[1] : "")
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            request.headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let body = data[end.upperBound...]
        guard body.count >= Int(request.headers["content-length"] ?? "0") ?? 0 else { return nil }
        request.body = Data(body)
        return request
    }
}

/// A bucket that speaks as much of S3 as the app and the CLI use.
final class LocalBucket: @unchecked Sendable {
    private let lock = NSLock()
    private var objects: [String: Data] = [:]
    private var down = false
    private var rule: Rule = { $1() }
    private(set) var server: LocalServer!
    static let name = "test-meetings"
    /// Gets a request and what carries it out, and gives the answer: another one, or none.
    typealias Rule = @Sendable (LocalServer.Request, () -> LocalServer.Response) -> LocalServer.Response

    var endpoint: String { server.url("/\(Self.name)") }
    var keys: [String] { lock.withLock { objects.keys.sorted() } }
    var contents: [Data] { lock.withLock { Array(objects.values) } }
    func setDown(_ value: Bool) { lock.withLock { down = value } }
    func setRule(_ value: @escaping Rule) { lock.withLock { rule = value } }

    init() throws {
        server = try LocalServer { [unowned self] request in lock.withLock { rule }(request) { answer(request) } }
    }

    private func answer(_ request: LocalServer.Request) -> LocalServer.Response {
        lock.withLock {
            if down { return .init(status: 503) }
            let key = String(request.path.dropFirst(Self.name.count + 2))
            switch request.method {
            case "PUT":
                let etag = objects[key].map { "\"\($0.md5)\"" }
                if let wanted = request.headers["if-match"], wanted != etag { return .init(status: 412) }
                if request.headers["if-none-match"] == "*", etag != nil { return .init(status: 412) }
                objects[key] = request.body
                return .init(headers: ["ETag": "\"\(request.body.md5)\""])
            case "DELETE":
                objects[key] = nil
                return .init(status: 204)
            case "GET" where key.isEmpty:
                let prefix = URLComponents(string: "?" + request.query)?.queryItems?.first { $0.name == "prefix" }?.value ?? ""
                let found = objects.filter { $0.key.hasPrefix(prefix) }.sorted { $0.key < $1.key }
                    .map { "<Contents><Key>\($0.key)</Key><Size>\($0.value.count)</Size><ETag>&quot;\($0.value.md5)&quot;</ETag></Contents>" }.joined()
                return .init(body: Data("<ListBucketResult><IsTruncated>false</IsTruncated>\(found)</ListBucketResult>".utf8))
            default:
                guard let data = objects[key] else { return .init(status: 404) }
                let etag = "\"\(data.md5)\""
                return request.headers["if-none-match"] == etag ? .init(status: 304) : .init(headers: ["ETag": etag, "Date": "Wed, 23 Dec 2026 06:00:00 GMT", "Content-Type": "application/json"], body: data)
            }
        }
    }
}
