import AppKit
import Combine
import Foundation
import KikitoriR2
import Network

/// Callbacks that `MeetingLibrary` fires when meetings or folders change, keeping the library
/// decoupled from the R2 service and easy to test.
struct MeetingSyncHooks {
    var upsertMeeting: @MainActor (String) -> Void = { _ in }
    var deleteMeeting: @MainActor (String) -> Void = { _ in }
    var foldersChanged: @MainActor () -> Void = {}

    static let none = MeetingSyncHooks()
}

/// Abstract remote storage so sync logic can be tested without network access.
protocol R2RemoteStorage: Sendable {
    func verifyAndResolve(
        apiToken: String,
        preferredAccountId: String?,
        preferredBucket: String?,
        jurisdiction: R2Jurisdiction,
        customEndpoint: String?
    ) async throws -> R2ConnectionResult

    func verifyManualS3(config: R2ConnectionConfig) async throws -> R2ConnectionResult

    func createBucket(name: String, accountId: String, token: String) async throws -> R2Bucket

    func listBuckets(accountId: String, token: String) async -> Result<[R2Bucket], R2Error>

    func putObject(config: R2ConnectionConfig, key: String, data: Data, contentType: String) async throws

    func deleteObject(config: R2ConnectionConfig, key: String) async throws

    func listAllObjects(config: R2ConnectionConfig, prefix: String?) async throws -> [R2ObjectSummary]
}

struct LiveR2RemoteStorage: R2RemoteStorage {
    let client: CloudflareR2Client

    init(client: CloudflareR2Client = CloudflareR2Client()) {
        self.client = client
    }

    func verifyAndResolve(
        apiToken: String,
        preferredAccountId: String?,
        preferredBucket: String?,
        jurisdiction: R2Jurisdiction,
        customEndpoint: String?
    ) async throws -> R2ConnectionResult {
        try await client.verifyAndResolve(
            apiToken: apiToken,
            preferredAccountId: preferredAccountId,
            preferredBucket: preferredBucket,
            jurisdiction: jurisdiction,
            customEndpoint: customEndpoint
        )
    }

    func verifyManualS3(config: R2ConnectionConfig) async throws -> R2ConnectionResult {
        try await client.verifyManualS3(config: config)
    }

    func createBucket(name: String, accountId: String, token: String) async throws -> R2Bucket {
        try await client.createBucket(name: name, accountId: accountId, token: token)
    }

    func listBuckets(accountId: String, token: String) async -> Result<[R2Bucket], R2Error> {
        await client.listBuckets(accountId: accountId, token: token)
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
    func deleteAll() { R2KeychainStore.deleteAll(service: service) }
}

/// One-way (Mac -> Cloudflare R2) sync coordinator with persistent queue, offline retry, and
/// connection verification.
@MainActor
final class R2SyncService: ObservableObject {
    enum ConnectionState: Equatable {
        case idle
        case checking
        case connected(R2ConnectionResult)
        case needsAccountId(message: String)
        case failed(String)
    }

    @Published var settings: R2SettingsSnapshot {
        didSet { R2SettingsStore.save(settings, to: defaults) }
    }
    @Published private(set) var queue: R2SyncQueueState
    @Published private(set) var isSyncing = false
    @Published private(set) var connectionState: ConnectionState = .idle
    @Published private(set) var hasStoredToken = false
    @Published private(set) var hasStoredManualKeys = false
    @Published private(set) var availableAccounts: [R2Account] = []
    @Published private(set) var availableBuckets: [R2Bucket] = []
    @Published private(set) var isCreatingBucket = false
    @Published private(set) var bucketCreateError: String?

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

    var isConfigured: Bool {
        guard !settings.bucket.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if settings.useManualS3 {
            return hasStoredManualKeys && (!settings.accountId.isEmpty || !settings.customEndpoint.isEmpty)
        }
        return !settings.accountId.isEmpty && (hasStoredManualKeys || hasStoredToken)
    }

    var pendingCount: Int { queue.pendingCount }
    var lastSyncedAt: Date? { queue.lastSyncedAt }
    var lastError: String? { queue.lastError }

    func refreshCredentialFlags() {
        hasStoredToken = credentials.exists(.apiToken)
        hasStoredManualKeys = credentials.exists(.accessKeyId) && credentials.exists(.secretAccessKey)
    }

    /// Starts automatic retry on launch, network recovery, and app activation.
    func start() {
        if pathMonitor == nil {
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { [weak self] path in
                guard path.status == .satisfied else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.settings.enabled, self.queue.hasPendingWork else { return }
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
                    guard let self, self.settings.enabled, self.queue.hasPendingWork else { return }
                    await self.flush()
                }
            }
        }
        if settings.enabled && isConfigured && queue.hasPendingWork {
            Task { await flush() }
        }
    }

    // MARK: - Connection verification & credential management

    func verifyAndSaveToken(
        _ rawToken: String?,
        preferredAccountId: String? = nil,
        preferredBucket: String? = nil
    ) async {
        let token = rawToken?.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidateToken: String
        if let token, !token.isEmpty {
            candidateToken = token
        } else if let saved = credentials.load(.apiToken), !saved.isEmpty {
            candidateToken = saved
        } else {
            connectionState = .failed(R2Error.missingToken.description)
            return
        }

        let accountOverride = preferredAccountId ?? (settings.accountId.isEmpty ? nil : settings.accountId)
        let bucketOverride = preferredBucket ?? (settings.bucket.isEmpty ? nil : settings.bucket)

        connectionState = .checking
        bucketCreateError = nil

        do {
            let result = try await remote.verifyAndResolve(
                apiToken: candidateToken,
                preferredAccountId: accountOverride,
                preferredBucket: bucketOverride,
                jurisdiction: settings.jurisdiction,
                customEndpoint: settings.customEndpoint.isEmpty ? nil : settings.customEndpoint
            )

            guard credentials.save(candidateToken, for: .apiToken) else {
                connectionState = .failed("Keychain に API トークンを保存できませんでした。")
                return
            }
            if let accessKey = result.derivedAccessKeyId {
                credentials.save(accessKey, for: .accessKeyId)
            }
            if let secretKey = result.derivedSecretAccessKey {
                credentials.save(secretKey, for: .secretAccessKey)
            }
            refreshCredentialFlags()

            availableAccounts = result.accounts
            availableBuckets = result.buckets

            var updated = settings
            updated.useManualS3 = false
            updated.tokenKind = result.tokenKind
            if let account = result.selectedAccount {
                updated.accountId = account.id
                updated.accountName = account.name
            }
            if let bucket = result.selectedBucket {
                updated.bucket = bucket
                if let matched = result.buckets.first(where: { $0.name == bucket }) {
                    updated.jurisdiction = matched.resolvedJurisdiction
                }
            }
            settings = updated
            connectionState = .connected(result)
            log.info("r2 verified (\(result.tokenKind.rawValue, privacy: .public), bucket set: \(result.selectedBucket != nil, privacy: .public))")
        } catch let error as R2Error {
            switch error {
            case .missingAccountId, .accountLookupFailed:
                connectionState = .needsAccountId(message: error.description)
            default:
                connectionState = .failed(error.description)
            }
        } catch {
            connectionState = .failed(R2Error.network(error.localizedDescription).description)
        }
    }

    func verifyAndSaveManualS3(
        accountId: String,
        bucket: String,
        accessKeyId: String?,
        secretAccessKey: String?,
        jurisdiction: R2Jurisdiction,
        customEndpoint: String
    ) async {
        let keyId = accessKeyId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = secretAccessKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedKeyId = (keyId?.isEmpty == false ? keyId : credentials.load(.accessKeyId)) ?? ""
        let resolvedSecret = (secret?.isEmpty == false ? secret : credentials.load(.secretAccessKey)) ?? ""

        let config = R2ConnectionConfig(
            accountId: accountId,
            bucket: bucket,
            accessKeyId: resolvedKeyId,
            secretAccessKey: resolvedSecret,
            jurisdiction: jurisdiction,
            customEndpoint: customEndpoint.isEmpty ? nil : customEndpoint
        )

        connectionState = .checking
        do {
            let result = try await remote.verifyManualS3(config: config)
            guard credentials.save(config.accessKeyId, for: .accessKeyId),
                  credentials.save(config.secretAccessKey, for: .secretAccessKey) else {
                connectionState = .failed("Keychain に S3 キーを保存できませんでした。")
                return
            }
            refreshCredentialFlags()
            var updated = settings
            updated.useManualS3 = true
            updated.tokenKind = .manualS3
            updated.accountId = config.accountId
            updated.accountName = config.accountId
            updated.bucket = config.bucket
            updated.jurisdiction = config.jurisdiction
            updated.customEndpoint = customEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
            settings = updated
            connectionState = .connected(result)
        } catch {
            connectionState = .failed("\(error)")
        }
    }

    func createBucket(named rawName: String) async {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            bucketCreateError = "バケット名を入力してください。"
            return
        }
        guard !settings.accountId.isEmpty, let token = credentials.load(.apiToken), !token.isEmpty else {
            bucketCreateError = "バケットを作るには、先に Cloudflare API トークンで接続を検証してください。"
            return
        }
        isCreatingBucket = true
        bucketCreateError = nil
        defer { isCreatingBucket = false }
        do {
            let bucket = try await remote.createBucket(name: name, accountId: settings.accountId, token: token)
            if !availableBuckets.contains(where: { $0.name == bucket.name }) {
                availableBuckets.append(bucket)
            }
            var updated = settings
            updated.bucket = bucket.name
            updated.jurisdiction = bucket.resolvedJurisdiction
            settings = updated
            await verifyAndSaveToken(nil, preferredAccountId: settings.accountId, preferredBucket: bucket.name)
        } catch {
            bucketCreateError = "\(error)"
        }
    }

    func selectAccount(_ accountId: String) async {
        guard !accountId.isEmpty else { return }
        let matched = availableAccounts.first { $0.id == accountId }
        var updated = settings
        updated.accountId = accountId
        updated.accountName = matched?.name ?? accountId
        updated.bucket = ""
        settings = updated
        await verifyAndSaveToken(nil, preferredAccountId: accountId, preferredBucket: nil)
    }

    func selectBucket(_ bucketName: String) async {
        guard !bucketName.isEmpty else { return }
        var updated = settings
        updated.bucket = bucketName
        if let matched = availableBuckets.first(where: { $0.name == bucketName }) {
            updated.jurisdiction = matched.resolvedJurisdiction
        }
        settings = updated
        if settings.useManualS3 {
            await verifyAndSaveManualS3(
                accountId: settings.accountId,
                bucket: bucketName,
                accessKeyId: nil,
                secretAccessKey: nil,
                jurisdiction: settings.jurisdiction,
                customEndpoint: settings.customEndpoint
            )
        } else {
            await verifyAndSaveToken(nil, preferredAccountId: settings.accountId, preferredBucket: bucketName)
        }
    }

    func deleteCredentials() {
        credentials.deleteAll()
        refreshCredentialFlags()
        var updated = settings
        updated.enabled = false
        updated.accountId = ""
        updated.accountName = ""
        updated.bucket = ""
        updated.customEndpoint = ""
        updated.useManualS3 = false
        settings = updated
        availableAccounts = []
        availableBuckets = []
        connectionState = .idle
        bucketCreateError = nil
        retryTask?.cancel()
    }

    // MARK: - Sync queue & execution

    func enqueueUpsert(_ meetingId: String) {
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
        let folders = (try? FileManager.default.contentsOfDirectory(
            at: meetingsRoot, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        for folder in folders {
            guard let record = try? MeetingStore.readRecord(in: folder),
                  record.state == .done || record.state == .interrupted else { continue }
            queue.enqueueUpsert(record.id)
        }
        queue.enqueueFoldersChanged()
        queueStore.save(queue)
        Task { await flush() }
    }

    private func scheduleFlushIfEnabled() {
        guard settings.enabled && isConfigured else { return }
        Task { await flush() }
    }

    func flush() async {
        guard settings.enabled else { return }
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
            // 1. Delete removed meetings from R2.
            let deletes = queue.pendingDeletes
            for meetingId in deletes {
                try await deleteMeetingFromRemote(meetingId: meetingId, config: config)
                queue.completeDelete(meetingId)
                queueStore.save(queue)
            }

            // 2. Upload lightweight files for created/updated meetings.
            let upserts = queue.pendingUpserts
            for meetingId in upserts {
                try await uploadMeetingToRemote(meetingId: meetingId, config: config)
                queue.completeUpsert(meetingId)
                queueStore.save(queue)
            }

            // 3. Upload or remove folders.json.
            if queue.foldersDirty {
                try await uploadFoldersToRemote(config: config)
                queue.foldersDirty = false
                queueStore.save(queue)
            }

            // 4. Rebuild and upload index.json.
            if queue.indexDirty {
                let index = Self.buildIndex(meetingsRoot: meetingsRoot, folderStore: folderStore, now: now())
                let data = try R2JSON.makeEncoder(pretty: true).encode(index)
                try await remote.putObject(
                    config: config,
                    key: R2Layout.indexKey,
                    data: data,
                    contentType: "application/json; charset=utf-8"
                )
                queue.indexDirty = false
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
            customEndpoint: settings.customEndpoint.isEmpty ? nil : settings.customEndpoint
        )
        return config.endpointURL != nil ? config : nil
    }

    private func uploadMeetingToRemote(meetingId: String, config: R2ConnectionConfig) async throws {
        let folder = meetingsRoot.appendingPathComponent(meetingId, isDirectory: true)
        guard let record = try? MeetingStore.readRecord(in: folder) else {
            // Meeting was removed locally before upload ran; drop the stale upsert.
            return
        }
        guard record.state == .done || record.state == .interrupted else {
            // Do not upload in-progress recordings or transcriptions.
            return
        }
        for fileName in R2Layout.syncedMeetingFiles {
            let fileURL = folder.appendingPathComponent(fileName)
            guard FileManager.default.fileExists(atPath: fileURL.path) else { continue }
            let data = try Data(contentsOf: fileURL)
            try await remote.putObject(
                config: config,
                key: R2Layout.objectKey(meetingId: meetingId, fileName: fileName),
                data: data,
                contentType: R2Layout.contentType(for: fileName)
            )
        }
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
                participants: transcript?.speakerNames ?? [],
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
