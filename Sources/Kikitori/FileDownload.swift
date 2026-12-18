import Foundation

enum DownloadError: Error, CustomStringConvertible, Equatable {
    case http(Int)
    /// The server sent something else than the file that was asked for.
    case unexpected

    var description: String {
        switch self {
        case .http(let status): "配布元がエラーを返しました（HTTP \(status)）"
        case .unexpected: "配布元から届いた内容が違います"
        }
    }
}

/// Downloads one file of a known size, going on from what is on disk already.
final class FileDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let destination: URL
    private let bytes: Int
    /// Called with the size on disk as it grows, on the session's queue.
    private let progress: @Sendable (Int) -> Void
    // Touched only on the session's serial queue once the task runs.
    private var offset: Int
    private var handle: FileHandle?
    private var failure: Error?
    private var finish: CheckedContinuation<Void, Error>?

    private init(destination: URL, bytes: Int, progress: @escaping @Sendable (Int) -> Void) {
        (self.destination, self.bytes, self.progress) = (destination, bytes, progress)
        offset = HaasModelFolder.size(of: destination)
    }

    /// Returns when the file is complete. Cancelled or cut off, it leaves what arrived for the next call.
    static func run(_ source: URL, to destination: URL, bytes: Int, configuration: URLSessionConfiguration,
                    progress: @escaping @Sendable (Int) -> Void) async throws {
        let files = FileManager.default
        if HaasModelFolder.size(of: destination) > bytes { try files.removeItem(at: destination) }
        guard HaasModelFolder.size(of: destination) < bytes else { return }
        try files.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !files.fileExists(atPath: destination.path) { files.createFile(atPath: destination.path, contents: nil) }

        let download = FileDownload(destination: destination, bytes: bytes, progress: progress)
        let session = URLSession(configuration: configuration, delegate: download, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: source, timeoutInterval: 60)
        // Compressed, the sizes and ranges would be those of other bytes.
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if download.offset > 0 { request.setValue("bytes=\(download.offset)-", forHTTPHeaderField: "Range") }
        let task = session.dataTask(with: request)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                download.finish = continuation
                task.resume()
            }
        } onCancel: { task.cancel() }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        do {
            let http = response as? HTTPURLResponse
            switch http?.statusCode {
            case 200: offset = 0  // the whole file, whatever was asked for
            case 206 where http?.value(forHTTPHeaderField: "Content-Range")?.hasPrefix("bytes \(offset)-") == true: break
            case 206: throw DownloadError.unexpected
            default: throw DownloadError.http(http?.statusCode ?? 0)
            }
            let handle = try FileHandle(forWritingTo: destination)
            try handle.truncate(atOffset: UInt64(offset))
            try handle.seekToEnd()
            self.handle = handle
            completionHandler(.allow)
        } catch {
            failure = error
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard failure == nil else { return }
        do {
            guard offset + data.count <= bytes else { throw DownloadError.unexpected }
            try handle?.write(contentsOf: data)
            offset += data.count
            progress(offset)
        } catch {
            failure = error
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        try? handle?.close()
        if let error = failure ?? error {
            finish?.resume(throwing: error)
        } else if offset < bytes {
            finish?.resume(throwing: URLError(.networkConnectionLost))
        } else {
            finish?.resume()
        }
        finish = nil
    }
}
