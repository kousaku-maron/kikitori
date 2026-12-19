import CoreML
import Foundation

/// Gets the model onto this Mac when the user asks for it, and off again.
@MainActor
final class HaasModelInstaller: ObservableObject {
    enum State: Equatable {
        case absent
        case downloading
        /// Stopped by the user, or by quitting the app. Goes on from where it was.
        case paused
        case checking
        /// macOS compiles the model for this Mac, so that the first meeting need not wait for it.
        case preparing
        case installed
        case failed(String)
    }

    /// What turns checked files into a model that runs. Tests pass their own.
    struct Steps {
        /// Adds what the app loads to the folder of checked files.
        var compile: @Sendable (URL) async throws -> Void
        /// Loads the finished model once.
        var warmUp: @Sendable (URL) async throws -> Void
        var freeBytes: @Sendable (URL) -> Int
        var retryDelay: Duration = .seconds(2)
    }

    static let shared = HaasModelInstaller()

    /// What the model takes while it is being installed, beyond the download: the compiled copy and
    /// the system's cache.
    nonisolated static let workingBytes = 2_800_000_000
    /// What the installed model takes: 0.7 GB, and 0.6 GB in macOS's own cache for each of the two
    /// window lengths and for streaming. The app can neither see nor delete that cache.
    nonisolated static let diskBytes = 2_500_000_000

    @Published private(set) var state: State
    @Published private(set) var receivedBytes: Int

    let folder: HaasModelFolder
    private let steps: Steps
    private let configuration: URLSessionConfiguration
    private var work: Task<Void, Never>?

    /// `state` overrides what is on disk, for rendering previews.
    init(folder: HaasModelFolder = .current, steps: Steps = .real, configuration: URLSessionConfiguration = .ephemeral,
         state: State? = nil, receivedBytes: Int? = nil) {
        (self.folder, self.steps, self.configuration) = (folder, steps, configuration)
        let received = receivedBytes ?? folder.receivedBytes
        self.receivedBytes = received
        self.state = state ?? (folder.isInstalled ? .installed : received > 0 ? .paused : .absent)
    }

    var totalBytes: Int { folder.model.downloadBytes }

    var isWorking: Bool { [.downloading, .checking, .preparing].contains(state) }

    /// Starts, or goes on from where it stopped.
    func start() {
        guard !isWorking else { return }
        state = folder.isInstalled ? .preparing : .downloading
        let previous = work
        work = Task {
            await previous?.value
            let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Installing the speech model")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            do {
                try await install()
                state = .installed
            } catch {
                receivedBytes = folder.receivedBytes
                if Task.isCancelled {
                    state = folder.isInstalled ? .installed : receivedBytes > 0 ? .paused : .absent
                } else {
                    log.error("model install failed: \(String(describing: error), privacy: .public)")
                    state = .failed(Self.message(for: error))
                }
            }
        }
    }

    func pause() { work?.cancel() }

    /// Deletes the model, an unfinished download, and the caches macOS made from it.
    func remove() async {
        work?.cancel()
        await work?.value
        do {
            guard !HaasUse.isActive else { throw InstallError.inUse }
            try folder.remove()
            (state, receivedBytes) = (.absent, 0)
        } catch {
            state = .failed(Self.message(for: error))
        }
    }

    /// Waits until nothing is going on.
    func finishWork() async { await work?.value }

    private func install() async throws {
        if !folder.isInstalled {
            try folder.makePartial()
            if !folder.installFromOtherApp() { try await downloadAndCompile() }
        }
        state = .preparing
        try await steps.warmUp(folder.installed)
    }

    private func downloadAndCompile() async throws {
        receivedBytes = folder.receivedBytes
        let needed = totalBytes - receivedBytes + Self.workingBytes
        let free = steps.freeBytes(folder.root)
        guard free >= needed else { throw InstallError.diskFull(needed: needed, free: free) }
        for file in folder.model.files { try await download(file) }

        state = .checking
        let folder = folder
        if let bad = try await Self.inBackground({ try folder.firstBadFile() }) { throw InstallError.badFile(bad.path) }

        state = .preparing
        try await steps.compile(folder.partial)
        try Task.checkCancellation()
        try FileManager.default.moveItem(at: folder.partial, to: folder.installed)
    }

    private func download(_ file: HaasModel.File) async throws {
        let destination = folder.partial.appendingPathComponent(file.path)
        let before = receivedBytes - HaasModelFolder.size(of: destination)
        let meter = ProgressMeter { [weak self] size in
            Task { @MainActor in
                guard let self, self.state == .downloading else { return }
                self.receivedBytes = max(self.receivedBytes, before + size)
            }
        }
        var attempt = 0
        while true {
            let size = HaasModelFolder.size(of: destination)
            do {
                try await FileDownload.run(folder.model.source.appendingPathComponent(file.path), to: destination,
                                           bytes: file.bytes, configuration: configuration, progress: meter.update)
                receivedBytes = before + file.bytes
                return
            } catch let error where Self.isTemporary(error) && !Task.isCancelled {
                // A long download may be cut off many times; give up only when it stops moving.
                attempt = HaasModelFolder.size(of: destination) > size ? 1 : attempt + 1
                guard attempt < 4 else { throw error }
                log.error("model download cut off; going on: \(String(describing: error), privacy: .public)")
                try await Task.sleep(for: steps.retryDelay * attempt)
            }
        }
    }

    private nonisolated static func inBackground<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        let task = Task.detached(operation: work)
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    private static func isTemporary(_ error: Error) -> Bool {
        if case DownloadError.http(let status) = error { return status >= 500 || status == 429 }
        return error is URLError && (error as? URLError)?.code != .cancelled
    }

    private enum InstallError: Error, CustomStringConvertible {
        case diskFull(needed: Int, free: Int)
        case badFile(String)
        case inUse

        var description: String {
            switch self {
            case .diskFull(let needed, let free):
                "ディスクの空きが足りません。\(byteLabel(needed)) 必要ですが、空きは \(byteLabel(free)) です。"
            case .badFile: "届いたファイルの1つが正しくありませんでした。そのファイルだけ、もう一度ダウンロードします。"
            case .inUse: "文字起こしに使っている間は削除できません。終わってから、もう一度お試しください。"
            }
        }
    }

    private static func message(for error: Error) -> String {
        switch error {
        case let error as InstallError: error.description
        case let error as DownloadError: "ダウンロードできませんでした。\(error)。"
        case is URLError: "ダウンロードが途切れました。つながっているか確かめて、再開してください。"
        case let error as CocoaError where error.code == .fileWriteOutOfSpace: "ディスクの空きが足りなくなりました。"
        default: "準備できませんでした: \(error)"
        }
    }
}

extension HaasModelInstaller.Steps {
    static let real = HaasModelInstaller.Steps(
        compile: { folder in
            let compiled = folder.appendingPathComponent("encoder.mlmodelc")
            let temporary = try await MLModel.compileModel(at: folder.appendingPathComponent("encoder.mlpackage"))
            try? FileManager.default.removeItem(at: compiled)
            try FileManager.default.moveItem(at: temporary, to: compiled)
        },
        warmUp: { folder in
            // The compiled copy holds the same weights. Deleted only now that nothing needs the download again.
            try? FileManager.default.removeItem(at: folder.appendingPathComponent("encoder.mlpackage"))
            guard #available(macOS 15, *) else { return }
            try await HaasEngine(directory: folder).compile()
        },
        freeBytes: { folder in
            let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            return Int(values?.volumeAvailableCapacityForImportantUsage ?? 0)
        })
}

/// Passes on at most ten values a second.
private final class ProgressMeter: @unchecked Sendable {
    private let report: @Sendable (Int) -> Void
    private var last = ContinuousClock.now - .seconds(1)

    init(_ report: @escaping @Sendable (Int) -> Void) { self.report = report }

    /// Called on one download's serial queue.
    var update: @Sendable (Int) -> Void {
        { [self] size in
            guard .now - last >= .milliseconds(100) else { return }
            last = .now
            report(size)
        }
    }
}

/// e.g. 「717 MB」「2.5 GB」.
func byteLabel(_ bytes: Int) -> String {
    bytes < 1_000_000_000 ? "\(bytes / 1_000_000) MB" : String(format: "%.1f GB", Double(bytes) / 1e9)
}
