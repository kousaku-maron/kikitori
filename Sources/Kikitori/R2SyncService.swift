import AppKit
import Combine
import CryptoKit
import Foundation
import KikitoriR2
import Network

/// Callbacks that `MeetingLibrary` fires when meetings or folders change, keeping the library
/// decoupled from the R2 service and easy to test.
struct MeetingSyncHooks {
    var upsertMeeting: @MainActor (String) -> Void = { _ in }
    var deleteMeeting: @MainActor (String) -> Void = { _ in }
    var foldersChanged: @MainActor () -> Void = {}
    /// A final pass has written the text of this meeting.
    var transcribedMeeting: @MainActor (MeetingRecord) -> Void = { _ in }

    static let none = MeetingSyncHooks()
}

/// Abstract remote storage so sync logic can be tested without network access.
protocol R2RemoteStorage: Sendable {
    func verifyConnection(config: R2ConnectionConfig) async throws
    func putObject(config: R2ConnectionConfig, key: String, data: Data, contentType: String) async throws
    func deleteObject(config: R2ConnectionConfig, key: String) async throws
    func listAllObjects(config: R2ConnectionConfig, prefix: String?) async throws -> [R2ObjectSummary]
}

struct LiveR2RemoteStorage: R2RemoteStorage {
    let client: CloudflareR2Client

    init(client: CloudflareR2Client = CloudflareR2Client()) {
        self.client = client
    }

    func verifyConnection(config: R2ConnectionConfig) async throws {
        try await client.verifyConnection(config: config)
    }

    func putObject(config: R2ConnectionConfig, key: String, data: Data, contentType: String) async throws {
        try await client.putObject(config: config, key: key, data: data, contentType: contentType)
    }

    func deleteObject(config: R2ConnectionConfig, key: String) async throws {
        try await client.deleteObject(config: config, key: key)
    }

    func listAllObjects(config: R2ConnectionConfig, prefix: String?) async throws -> [R2ObjectSummary] {
        try await client.listAllObjects(config: config, prefix: prefix)
    }
}

/// Abstract credential provider so tests never touch the login keychain.
protocol R2CredentialStorage: Sendable {
    func load(_ account: R2KeychainStore.Account) -> String?
    func exists(_ account: R2KeychainStore.Account) -> Bool
    @discardableResult func save(_ value: String, for account: R2KeychainStore.Account) -> Bool
    func delete(_ account: R2KeychainStore.Account)
    func deleteAll()
}

struct KeychainR2CredentialStorage: R2CredentialStorage {
    let service: String

    init(service: String = AppEdition.current.r2KeychainService) {
        self.service = service
    }

    func load(_ account: R2KeychainStore.Account) -> String? { R2KeychainStore.load(account, service: service) }
    func exists(_ account: R2KeychainStore.Account) -> Bool { R2KeychainStore.exists(account, service: service) }
    func save(_ value: String, for account: R2KeychainStore.Account) -> Bool { R2KeychainStore.save(value, for: account, service: service) }
    func delete(_ account: R2KeychainStore.Account) { R2KeychainStore.delete(account, service: service) }
    func deleteAll() { R2KeychainStore.deleteAll(service: service) }
}

/// One-way (Mac -> Cloudflare R2) sync coordinator using bucket-scoped R2 API tokens only.
@MainActor
final class R2SyncService: ObservableObject {
    enum ConnectionState: Equatable {
        case idle
        case checking
        case connected
        case failed(String)
    }

    @Published var settings: R2SettingsSnapshot {
        didSet { R2SettingsStore.save(settings, to: defaults) }
    }
    @Published private(set) var queue: R2SyncQueueState
    @Published private(set) var isSyncing = false
    @Published private(set) var connectionState: ConnectionState = .idle
    @Published private(set) var hasStoredKeys = false
    @Published private(set) var hasLegacyToken = false

    /// Told after index.json is in the bucket, with what it newly names or no longer does. Every
    /// meeting is told at least once; the same content can come again.
    var published: @MainActor (R2Publication) -> Void = { _ in }

    private let remote: R2RemoteStorage
    private let credentials: R2CredentialStorage
    private let defaults: UserDefaults
    private let queueStore: R2SyncQueueStore
    private let meetingsRoot: URL
    private let folderStore: MeetingFolderStore
    private let now: () -> Date

    private var retryTask: Task<Void, Never>?
    private var retryAttempt = 0
    private var pathMonitor: NWPathMonitor?
    private var activationObserver: NSObjectProtocol?
    private var flushRequestedWhileRunning = false
    /// The meetings changed since their upload began, which may have missed the change.
    private var changedWhileSending: Set<String> = []

    private static let backoffSeconds: [TimeInterval] = [5, 15, 60, 300]

    init(
        remote: R2RemoteStorage = LiveR2RemoteStorage(),
        credentials: R2CredentialStorage = KeychainR2CredentialStorage(),
        defaults: UserDefaults = .standard,
        queueStore: R2SyncQueueStore = R2SyncQueueStore(),
        meetingsRoot: URL = MeetingStore.meetingsRoot,
        folderStore: MeetingFolderStore = MeetingFolderStore(),
        now: @escaping () -> Date = Date.init
    ) {
        self.remote = remote
        self.credentials = credentials
        self.defaults = defaults
        self.queueStore = queueStore
        self.meetingsRoot = meetingsRoot
        self.folderStore = folderStore
        self.now = now
        self.settings = R2SettingsStore.load(from: defaults)
        self.queue = queueStore.load()
        refreshCredentialFlags()
    }

    deinit {
        retryTask?.cancel()
        pathMonitor?.cancel()
        if let activationObserver {
            NotificationCenter.default.removeObserver(activationObserver)
        }
    }

    var hooks: MeetingSyncHooks {
        MeetingSyncHooks(
            upsertMeeting: { [weak self] id in self?.enqueueUpsert(id) },
            deleteMeeting: { [weak self] id in self?.enqueueDelete(id) },
            foldersChanged: { [weak self] in self?.enqueueFoldersChanged() }
        )
    }

    /// True when a previous general Cloudflare API token configuration needs to be replaced.
    var needsReconfiguration: Bool {
        hasLegacyToken || settings.usesLegacyAPIToken
    }

    var isConfigured: Bool {
        guard !needsReconfiguration else { return false }
        guard hasStoredKeys else { return false }
        guard !settings.bucket.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return !settings.endpoint.isEmpty || !settings.accountId.isEmpty
    }

    var pendingCount: Int { queue.pendingCount }
    var lastSyncedAt: Date? { queue.lastSyncedAt }
    var lastError: String? { queue.lastError }

    func refreshCredentialFlags() {
        hasLegacyToken = credentials.exists(.legacyApiToken)
        hasStoredKeys = credentials.exists(.accessKeyId) && credentials.exists(.secretAccessKey)
    }

    /// Starts automatic retry on launch, network recovery, and app activation.
    func start() {
        enqueueUnsentParticipants()
        if pathMonitor == nil {
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { [weak self] path in
                guard path.status == .satisfied else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.settings.enabled, self.isConfigured, self.queue.hasPendingWork else { return }
                    self.retryAttempt = 0
                    await self.flush()
                }
            }
            monitor.start(queue: DispatchQueue(label: "app.kikitori.r2.network"))
            pathMonitor = monitor
        }
        if activationObserver == nil {
            activationObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.settings.enabled, self.isConfigured, self.queue.hasPendingWork else { return }
                    await self.flush()
                }
            }
        }
        if settings.enabled && isConfigured && queue.hasPendingWork {
            Task { await flush() }
        }
    }

    // MARK: - Connection verification & credential management

    /// Parses a bucket-scoped or bucketless S3 Endpoint URL, verifies access via
    /// `ListObjectsV2 (max-keys=1)`, and saves the credentials to Keychain on success.
    func verifyAndSave(
        endpoint rawEndpoint: String,
        bucket rawBucket: String,
        accessKeyId rawAccessKeyId: String?,
        secretAccessKey rawSecretAccessKey: String?
    ) async {
        guard let parsed = R2ParsedEndpoint.parse(rawEndpoint) else {
            connectionState = .failed(R2Error.invalidEndpoint.description)
            return
        }

        let explicitBucket = rawBucket.trimmingCharacters(in: .whitespacesAndNewlines)
        let bucket = !explicitBucket.isEmpty ? explicitBucket : (parsed.bucket ?? "")
        guard !bucket.isEmpty else {
            connectionState = .failed(R2Error.missingBucket.description)
            return
        }

        let inputKeyId = rawAccessKeyId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let inputSecret = rawSecretAccessKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        let canReuseStored = hasStoredKeys && !needsReconfiguration
        let resolvedKeyId = (inputKeyId?.isEmpty == false ? inputKeyId : (canReuseStored ? credentials.load(.accessKeyId) : nil)) ?? ""
        let resolvedSecret = (inputSecret?.isEmpty == false ? inputSecret : (canReuseStored ? credentials.load(.secretAccessKey) : nil)) ?? ""

        guard !resolvedKeyId.isEmpty, !resolvedSecret.isEmpty else {
            connectionState = .failed(R2Error.missingS3Credentials.description)
            return
        }

        let config = R2ConnectionConfig(
            accountId: parsed.accountId,
            bucket: bucket,
            accessKeyId: resolvedKeyId,
            secretAccessKey: resolvedSecret,
            jurisdiction: parsed.jurisdiction,
            customEndpoint: parsed.baseEndpoint
        )

        connectionState = .checking
        do {
            try await remote.verifyConnection(config: config)
            guard credentials.save(config.accessKeyId, for: .accessKeyId),
                  credentials.save(config.secretAccessKey, for: .secretAccessKey) else {
                connectionState = .failed("Keychain に R2 の認証情報を保存できませんでした。")
                return
            }
            credentials.delete(.legacyApiToken)
            refreshCredentialFlags()

            var updated = settings
            updated.accountId = config.accountId
            updated.bucket = config.bucket
            updated.jurisdiction = config.jurisdiction
            updated.endpoint = parsed.baseEndpoint
            updated.usesLegacyAPIToken = false
            settings = updated
            connectionState = .connected
            log.info("r2 verified (bucket-scoped S3 token)")
        } catch {
            connectionState = .failed("\(error)")
        }
    }

    func deleteCredentials() {
        credentials.deleteAll()
        refreshCredentialFlags()
        var updated = settings
        updated.enabled = false
        updated.accountId = ""
        updated.bucket = ""
        updated.jurisdiction = .default
        updated.endpoint = ""
        updated.usesLegacyAPIToken = false
        settings = updated
        connectionState = .idle
        retryTask?.cancel()
    }

    // MARK: - Sync queue & execution

    func enqueueUpsert(_ meetingId: String) {
        changedWhileSending.insert(meetingId)
        queue.enqueueUpsert(meetingId)
        queueStore.save(queue)
        scheduleFlushIfEnabled()
    }

    func enqueueDelete(_ meetingId: String) {
        queue.enqueueDelete(meetingId)
        queueStore.save(queue)
        scheduleFlushIfEnabled()
    }

    func enqueueFoldersChanged() {
        queue.enqueueFoldersChanged()
        queueStore.save(queue)
        scheduleFlushIfEnabled()
    }

    /// Enqueues all settled local meetings plus folders and index (for initial sync or manual resync).
    func enqueueAllMeetings() {
        enqueueSettledMeetings { _ in true }
        queue.enqueueFoldersChanged()
        queueStore.save(queue)
        Task { await flush() }
    }

    /// Once, puts the meetings in line whose participants.json an older version did not send.
    private func enqueueUnsentParticipants() {
        guard queue.participantsQueued != true else { return }
        enqueueSettledMeetings {
            FileManager.default.fileExists(atPath: $0.appendingPathComponent(MeetingStore.participantsFileName).path)
        }
        queue.participantsQueued = true
        queueStore.save(queue)
    }

    private func enqueueSettledMeetings(where isIncluded: (URL) -> Bool) {
        let folders = (try? FileManager.default.contentsOfDirectory(
            at: meetingsRoot, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        for folder in folders where isIncluded(folder) {
            guard let record = try? MeetingStore.readRecord(in: folder),
                  record.state == .done || record.state == .interrupted else { continue }
            queue.enqueueUpsert(record.id)
        }
    }

    private func scheduleFlushIfEnabled() {
        guard settings.enabled && isConfigured else { return }
        Task { await flush() }
    }

    func flush() async {
        guard settings.enabled, isConfigured else { return }
        guard let config = currentConnectionConfig() else { return }
        if isSyncing {
            flushRequestedWhileRunning = true
            return
        }

        retryTask?.cancel()
        isSyncing = true
        flushRequestedWhileRunning = false
        defer { isSyncing = false }

        do {
            let deletes = queue.pendingDeletes
            for meetingId in deletes {
                try await deleteMeetingFromRemote(meetingId: meetingId, config: config)
                queue.completeDelete(meetingId)
                queueStore.save(queue)
            }

            let upserts = queue.pendingUpserts
            for meetingId in upserts {
                changedWhileSending.remove(meetingId)
                let sent = try await uploadMeetingToRemote(meetingId: meetingId, config: config)
                if !changedWhileSending.contains(meetingId) { queue.completeUpsert(meetingId, sent: sent) }
                queueStore.save(queue)
            }

            if queue.foldersDirty {
                try await uploadFoldersToRemote(config: config)
                queue.foldersDirty = false
                queueStore.save(queue)
            }

            if queue.indexDirty {
                // Before the index is built, so that a change during its upload asks for another one.
                queue.indexDirty = false
                do {
                    let index = Self.buildIndex(meetingsRoot: meetingsRoot, folderStore: folderStore, now: now())
                    let data = try R2JSON.makeEncoder(pretty: true).encode(index)
                    try await remote.putObject(
                        config: config,
                        key: R2Layout.indexKey,
                        data: data,
                        contentType: "application/json; charset=utf-8"
                    )
                    tellPublished(index)
                } catch {
                    queue.indexDirty = true
                    throw error
                }
            }

            queue.lastSyncedAt = now()
            queue.lastError = nil
            retryAttempt = 0
            queueStore.save(queue)

            if flushRequestedWhileRunning && queue.hasPendingWork {
                flushRequestedWhileRunning = false
                Task { await flush() }
            }
        } catch {
            queue.lastError = "\(error)"
            queueStore.save(queue)
            log.error("r2 sync failed: \(String(describing: error), privacy: .public)")
            scheduleRetry()
        }
    }

    private func scheduleRetry() {
        retryTask?.cancel()
        let delay = Self.backoffSeconds[min(retryAttempt, Self.backoffSeconds.count - 1)]
        retryAttempt += 1
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, self.settings.enabled, self.queue.hasPendingWork else { return }
            await self.flush()
        }
    }

    private func currentConnectionConfig() -> R2ConnectionConfig? {
        guard !needsReconfiguration else { return nil }
        guard !settings.bucket.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        guard let accessKey = credentials.load(.accessKeyId), !accessKey.isEmpty,
              let secretKey = credentials.load(.secretAccessKey), !secretKey.isEmpty else {
            return nil
        }
        let config = R2ConnectionConfig(
            accountId: settings.accountId,
            bucket: settings.bucket,
            accessKeyId: accessKey,
            secretAccessKey: secretKey,
            jurisdiction: settings.jurisdiction,
            customEndpoint: settings.endpoint.isEmpty ? nil : settings.endpoint
        )
        return config.endpointURL != nil ? config : nil
    }

    /// `index` is in the bucket now. A meeting it leaves out is being transcribed again or gone, and
    /// comes back into the line when that is over.
    private func tellPublished(_ index: R2Index) {
        guard var news = queue.unindexed else { return }
        let indexed = Set(index.meetings.map(\.id))
        news.uploaded.removeAll { !indexed.contains($0.id) }
        published(news)
        // After the listener has saved it.
        queue.unindexed = nil
        queueStore.save(queue)
    }

    /// Returns what was sent, or nil when the meeting is gone or being written.
    private func uploadMeetingToRemote(meetingId: String, config: R2ConnectionConfig) async throws -> PublishedMeeting? {
        let folder = meetingsRoot.appendingPathComponent(meetingId, isDirectory: true)
        guard let record = try? MeetingStore.readRecord(in: folder) else { return nil }
        guard record.state == .done || record.state == .interrupted else { return nil }
        let isFinal = MeetingStore.readTranscript(in: folder)?.pass == .final
        var content = SHA256()
        content.update(data: Data((record.title ?? "").utf8))
        for fileName in R2Layout.syncedMeetingFiles {
            let fileURL = folder.appendingPathComponent(fileName)
            guard FileManager.default.fileExists(atPath: fileURL.path) else { continue }
            let data = try Data(contentsOf: fileURL)
            if [MeetingStore.transcriptFileName, MeetingStore.participantsFileName].contains(fileName) {
                content.update(data: Data("\0\(fileName)\0".utf8))
                content.update(data: data)
            }
            try await remote.putObject(
                config: config,
                key: R2Layout.objectKey(meetingId: meetingId, fileName: fileName),
                data: data,
                contentType: R2Layout.contentType(for: fileName)
            )
        }
        return PublishedMeeting(id: meetingId, endedAt: record.endedAt ?? record.startedAt, content: R2Crypto.hex(Array(content.finalize())), isFinal: isFinal)
    }

    private func deleteMeetingFromRemote(meetingId: String, config: R2ConnectionConfig) async throws {
        let prefix = R2Layout.meetingPrefix(id: meetingId)
        var keys = Set(R2Layout.syncedMeetingFiles.map { prefix + $0 })
        if let existing = try? await remote.listAllObjects(config: config, prefix: prefix) {
            for obj in existing {
                keys.insert(obj.key)
            }
        }
        for key in keys.sorted() {
            try await remote.deleteObject(config: config, key: key)
        }
    }

    private func uploadFoldersToRemote(config: R2ConnectionConfig) async throws {
        let file = folderStore.file
        guard FileManager.default.fileExists(atPath: file.path) else {
            try await remote.deleteObject(config: config, key: R2Layout.foldersKey)
            return
        }
        let data = try Data(contentsOf: file)
        try await remote.putObject(
            config: config,
            key: R2Layout.foldersKey,
            data: data,
            contentType: "application/json; charset=utf-8"
        )
    }

    /// Builds `index.json` from settled local meetings (`done` / `interrupted`) and `folders.json`.
    /// Never includes audio files or in-progress recordings.
    static func buildIndex(meetingsRoot: URL, folderStore: MeetingFolderStore, now: Date = Date()) -> R2Index {
        let foldersData = folderStore.load()
        let folderMap = Dictionary(uniqueKeysWithValues: foldersData.folders.map { ($0.id, $0.name) })
        let r2Folders = foldersData.folders.map { R2Folder(id: $0.id, name: $0.name) }

        let directories = (try? FileManager.default.contentsOfDirectory(
            at: meetingsRoot, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []

        var summaries: [R2MeetingSummary] = []
        for dir in directories {
            guard let record = try? MeetingStore.readRecord(in: dir),
                  record.state == .done || record.state == .interrupted else {
                continue
            }
            let files = R2Layout.syncedMeetingFiles.filter {
                FileManager.default.fileExists(atPath: dir.appendingPathComponent($0).path)
            }
            let transcript = MeetingStore.readTranscript(in: dir)
            let folderId = foldersData.meetings[record.id]
            summaries.append(R2MeetingSummary(
                id: record.id,
                state: record.state.rawValue,
                startedAt: record.startedAt,
                endedAt: record.endedAt,
                title: record.title,
                folderId: folderId,
                folderName: folderId.flatMap { folderMap[$0] },
                participants: Transcript.names(of: transcript, inCall: MeetingStore.readParticipants(in: dir)),
                hasTranscript: transcript != nil,
                pass: transcript?.pass.rawValue,
                segmentCount: transcript?.visibleSegments.count ?? 0,
                files: files
            ))
        }
        summaries.sort { $0.startedAt > $1.startedAt }
        return R2Index(updatedAt: now, folders: r2Folders, meetings: summaries)
    }
}
