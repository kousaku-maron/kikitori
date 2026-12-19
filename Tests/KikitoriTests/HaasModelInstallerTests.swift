import CryptoKit
import XCTest
@testable import Kikitori

/// A file server in the test process: it honors Range, and can cut a file off or change it.
private final class FileServer: URLProtocol {
    struct Plan {
        var files: [String: Data] = [:]
        /// Cuts the next answers for a file off after so many bytes, one entry for each answer.
        var cuts: [String: [Int]] = [:]
        var ignoresRange = false
        var status: Int?
        /// Never ends an answer, so that a test can stop it.
        var hangs = false
        var requests: [(file: String, range: String?)] = []
    }

    private static let lock = NSLock()
    private static var _plan = Plan()
    static var plan: Plan {
        get { lock.withLock { _plan } }
        set { lock.withLock { _plan = newValue } }
    }

    static var configuration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FileServer.self]
        return configuration
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let name = request.url!.lastPathComponent
        let range = request.value(forHTTPHeaderField: "Range")
        Self.plan.requests.append((name, range))
        let plan = Self.plan
        let data = plan.files[name]!
        let offset = plan.ignoresRange ? 0 : range.flatMap { Int($0.dropFirst("bytes=".count).dropLast()) } ?? 0
        let status = plan.status ?? (offset > 0 ? 206 : 200)
        let headers = offset > 0 ? ["Content-Range": "bytes \(offset)-\(data.count - 1)/\(data.count)"] : [:]
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!,
                            cacheStoragePolicy: .notAllowed)
        var rest = data[offset...]
        let cut = plan.cuts[name]?.first
        if let cut {
            Self.plan.cuts[name]!.removeFirst()
            rest = rest.prefix(cut)
        }
        client?.urlProtocol(self, didLoad: Data(rest))
        if plan.hangs { return }
        if cut != nil {
            // Right after the data, URLSession would drop the data.
            Thread.sleep(forTimeInterval: 0.05)
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
        } else {
            client?.urlProtocolDidFinishLoading(self)
        }
    }
}

@MainActor
final class HaasModelInstallerTests: XCTestCase {
    private var scratch: URL!
    private var folder: HaasModelFolder!
    private let contents = ["weights.bin": Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0 &* 31) }), "vocab.json": Data("[]".utf8)]

    override func setUp() async throws {
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-model-\(UUID().uuidString)")
        let files = contents.sorted { $0.key > $1.key }.map { name, data in
            HaasModel.File(path: "nested/\(name)", bytes: data.count,
                           sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
        }
        folder = HaasModelFolder(model: HaasModel(revision: "r1", source: URL(string: "https://example.invalid/model/")!, files: files),
                                 root: scratch.appendingPathComponent("models"), systemCache: scratch.appendingPathComponent("cache"))
        FileServer.plan = .init(files: contents)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: scratch) }

    private func installer(free: Int = .max, compile: @escaping @Sendable (URL) async throws -> Void = { _ in },
                           warmUp: @escaping @Sendable (URL) async throws -> Void = { _ in }) -> HaasModelInstaller {
        HaasModelInstaller(folder: folder, steps: .init(compile: compile, warmUp: warmUp, freeBytes: { _ in free }, retryDelay: .milliseconds(1)),
                           configuration: FileServer.configuration)
    }

    private func installedFile(_ name: String) throws -> Data {
        try Data(contentsOf: folder.installed.appendingPathComponent("nested/\(name)"))
    }

    func testNothingIsDownloadedUntilTheUserAsks() async throws {
        let installer = installer()
        XCTAssertEqual(installer.state, .absent)
        XCTAssertTrue(FileServer.plan.requests.isEmpty)

        installer.start()
        await installer.finishWork()
        XCTAssertEqual(installer.state, .installed)
        XCTAssertEqual(try installedFile("weights.bin"), contents["weights.bin"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.partial.path))
        XCTAssertEqual(try folder.root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        XCTAssertEqual(self.installer().state, .installed, "the next launch")
    }

    func testPausedItGoesOnFromWhereItWasEvenAfterARestart() async throws {
        FileServer.plan.hangs = true
        FileServer.plan.files["weights.bin"] = contents["weights.bin"]!.prefix(120_000)
        let first = installer()
        first.start()
        while folder.receivedBytes < 120_000 { try await Task.sleep(for: .milliseconds(5)) }
        first.pause()
        await first.finishWork()
        XCTAssertEqual(first.state, .paused)
        XCTAssertFalse(folder.isInstalled)

        FileServer.plan = .init(files: contents)
        let second = installer()
        XCTAssertEqual(second.state, .paused)
        XCTAssertEqual(second.receivedBytes, 120_000)
        second.start()
        await second.finishWork()
        XCTAssertEqual(second.state, .installed)
        XCTAssertEqual(FileServer.plan.requests.first?.range, "bytes=120000-")
        XCTAssertEqual(try installedFile("weights.bin"), contents["weights.bin"])
    }

    func testAConnectionThatKeepsBreakingStillGetsThere() async throws {
        FileServer.plan.cuts["weights.bin"] = Array(repeating: 25_000, count: 7)
        let installer = installer()
        installer.start()
        await installer.finishWork()
        XCTAssertEqual(installer.state, .installed)
        XCTAssertEqual(try installedFile("weights.bin"), contents["weights.bin"])
    }

    func testAServerWithoutRangesSendsTheFileAgain() async throws {
        FileServer.plan.ignoresRange = true
        FileServer.plan.cuts["weights.bin"] = [50_000]
        let installer = installer()
        installer.start()
        await installer.finishWork()
        XCTAssertEqual(installer.state, .installed)
        XCTAssertEqual(try installedFile("weights.bin"), contents["weights.bin"])
    }

    func testAChangedFileIsRefusedAndOnlyThatOneIsDownloadedAgain() async throws {
        var changed = contents["weights.bin"]!
        changed[1000] ^= 1
        FileServer.plan.files["weights.bin"] = changed
        let installer = installer(compile: { _ in XCTFail("nothing unchecked may be compiled") })
        installer.start()
        await installer.finishWork()
        guard case .failed = installer.state else { return XCTFail("\(installer.state)") }
        XCTAssertFalse(folder.isInstalled)

        FileServer.plan = .init(files: contents)
        let again = self.installer()
        again.start()
        await again.finishWork()
        XCTAssertEqual(again.state, .installed)
        XCTAssertEqual(FileServer.plan.requests.map(\.file), ["weights.bin"])
    }

    func testAFullDiskIsSaidBeforeAnythingIsDownloaded() async {
        let installer = installer(free: 1_000_000_000)
        installer.start()
        await installer.finishWork()
        guard case .failed(let message) = installer.state else { return XCTFail("\(installer.state)") }
        XCTAssertTrue(message.contains("空き"), message)
        XCTAssertTrue(FileServer.plan.requests.isEmpty)
    }

    func testARefusalByTheServerIsShown() async {
        FileServer.plan.status = 404
        let installer = installer()
        installer.start()
        await installer.finishWork()
        XCTAssertEqual(installer.state, .failed("ダウンロードできませんでした。配布元がエラーを返しました（HTTP 404）。"))
        XCTAssertEqual(FileServer.plan.requests.count, 1)
    }

    func testPreparingThatFailsCanBeTriedAgainWithoutDownloading() async {
        struct Broken: Error {}
        let first = installer(warmUp: { _ in throw Broken() })
        first.start()
        await first.finishWork()
        guard case .failed = first.state else { return XCTFail("\(first.state)") }
        let count = FileServer.plan.requests.count
        let second = installer()
        second.start()
        await second.finishWork()
        XCTAssertEqual(second.state, .installed)
        XCTAssertEqual(FileServer.plan.requests.count, count)
    }

    func testAModelOfTheOtherAppIsCopiedInsteadOfDownloadedAndLeftAsItIs() async throws {
        let other = scratch.appendingPathComponent("other/r1")
        try FileManager.default.createDirectory(at: other.appendingPathComponent("nested"), withIntermediateDirectories: true)
        for (name, data) in contents { try data.write(to: other.appendingPathComponent("nested/\(name)")) }
        folder.otherApp = other

        let installer = installer(compile: { _ in XCTFail("the other app did that") })
        XCTAssertEqual(installer.state, .absent)
        installer.start()
        await installer.finishWork()
        XCTAssertEqual(installer.state, .installed)
        XCTAssertTrue(FileServer.plan.requests.isEmpty)
        XCTAssertEqual(try installedFile("weights.bin"), contents["weights.bin"])

        await installer.remove()
        XCTAssertEqual(installer.state, .absent)
        XCTAssertEqual(try Data(contentsOf: other.appendingPathComponent("nested/weights.bin")), contents["weights.bin"])
    }

    func testWithoutAModelOfTheOtherAppItIsDownloaded() async throws {
        folder.otherApp = scratch.appendingPathComponent("other/r1")
        let installer = installer()
        installer.start()
        await installer.finishWork()
        XCTAssertEqual(installer.state, .installed)
        XCTAssertEqual(FileServer.plan.requests.count, contents.count)
    }

    func testDeletingTakesTheModelAndTheCachesButNotWhileItIsInUse() async throws {
        let installer = installer()
        installer.start()
        await installer.finishWork()
        try FileManager.default.createDirectory(at: folder.systemCache, withIntermediateDirectories: true)

        var use: HaasUse? = HaasUse()
        await installer.remove()
        guard case .failed = installer.state else { return XCTFail("\(installer.state)") }
        XCTAssertTrue(folder.isInstalled)
        _ = use
        use = nil

        await installer.remove()
        XCTAssertEqual(installer.state, .absent)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.root.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.systemCache.path))
    }

    func testTheAppKnowsAllTwelveFilesOfThePinnedRevision() {
        let model = HaasModel.current
        XCTAssertEqual(model.files.count, 12)
        XCTAssertEqual(model.downloadBytes / 1_000_000, 717)
        XCTAssertTrue(model.files.allSatisfy { $0.sha256.count == 64 })
        XCTAssertTrue(model.source.absoluteString.contains(model.revision))
    }
}
