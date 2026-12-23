import AppKit
import Combine
import Foundation
import KikitoriR2
import Network

/// Callbacks that `MeetingLibrary` fires when meetings or folders change, keeping the library
/// decoupled from the R2 service and easy to test.
struct MeetingSyncHooks {
    /// The files of the meeting are about to change.
    var willChangeMeeting: @MainActor (String) -> Void = { _ in }
    var upsertMeeting: @MainActor (String) -> Void = { _ in }
    /// The folder of the meeting is about to go. It must stay when this fails.
    var willDeleteMeeting: @MainActor (String) throws -> Void = { _ in }
    /// The folder could not be deleted after all.
    var keptMeeting: @MainActor (String) -> Void = { _ in }
    var deleteMeeting: @MainActor (String) -> Void = { _ in }
    var foldersChanged: @MainActor () -> Void = {}
    /// The IDs that no new meeting may have.
    var deletedMeetings: @MainActor () -> Set<String> = { [] }
    /// Whether another Mac recorded the meeting, and what that one is called.
    var recorder: @MainActor (MeetingRecord) -> MeetingRecorder = { _ in .thisMac }
    /// Whether what changes here reaches the other Macs.
    var isOn: @MainActor () -> Bool = { false }
    /// Whether the other Macs may have the meeting already.
    var isShared: @MainActor (String) -> Bool = { _ in false }
    /// A final pass has written the text of this meeting.
    var transcribedMeeting: @MainActor (MeetingRecord) -> Void = { _ in }

    static let none = MeetingSyncHooks()
}

/// Which Mac recorded a meeting. Only that one has the audio.
enum MeetingRecorder: Equatable {
    case thisMac
    /// `isCopy` when the meeting came here through the bucket.
    case other(name: String?, isCopy: Bool)

    var isCopy: Bool { if case .other(_, true) = self { true } else { false } }

    /// nil for this Mac.
    var label: String? {
        switch self {
        case .thisMac: nil
        case .other(let name?, _): "録音した Mac：\(name)"
        case .other(nil, _): "ほかの Mac で録音"
        }
    }
}

/// Abstract remote storage so sync logic can be tested without network access.
protocol R2RemoteStorage: Sendable {
    func verifyConnection(config: R2ConnectionConfig) async throws
    /// Returns the ETag. Throws `R2Error.changedMeanwhile` when `condition` does not hold.
    func putObject(config: R2ConnectionConfig, key: String, data: Data, contentType: String, condition: R2WriteCondition) async throws -> String
    func getObject(config: R2ConnectionConfig, key: String, unlessETag: String?, largest: Int) async throws -> R2Reading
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

    func putObject(config: R2ConnectionConfig, key: String, data: Data, contentType: String, condition: R2WriteCondition) async throws -> String {
        try await client.putObject(config: config, key: key, data: data, contentType: contentType, condition: condition)
    }

    func getObject(config: R2ConnectionConfig, key: String, unlessETag etag: String?, largest: Int) async throws -> R2Reading {
        try await client.getObject(config: config, key: key, unlessETag: etag, largest: largest)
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

/// The key of a run with `--data`, which leaves the keychain alone. The CLI takes the same variables.
struct EnvironmentR2Keys: R2CredentialStorage {
    func load(_ account: R2KeychainStore.Account) -> String? {
        switch account {
        case .accessKeyId: ProcessInfo.processInfo.environment["KIKITORI_R2_ACCESS_KEY_ID"]
        case .secretAccessKey: ProcessInfo.processInfo.environment["KIKITORI_R2_SECRET_ACCESS_KEY"]
        case .legacyApiToken: nil
        }
    }
    func exists(_ account: R2KeychainStore.Account) -> Bool { load(account) != nil }
    func save(_ value: String, for account: R2KeychainStore.Account) -> Bool { false }
    func delete(_ account: R2KeychainStore.Account) {}
    func deleteAll() {}
}

/// Keeps this Mac and the bucket in step: when `MeetingSync` runs, with which bucket-scoped R2 API
/// token, and what the settings say about it.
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
    /// Whether `lastError` goes away without the user, as when the network is back.
    @Published private(set) var errorPasses = false
    /// Whether `lastError` goes away only with another key.
    @Published private(set) var needsAnotherKey = false
    /// What the other Macs call this one.
    @Published private(set) var macName: String

    /// Told after index.json is in the bucket, with what this Mac changed. Every change is told at
    /// least once; the same content can come again.
    var published: @MainActor (R2Publication) -> Void { get { sync.published } set { sync.published = newValue } }
    /// Told what other Macs changed or deleted, or what has long been in the bucket.
    var learned: @MainActor ([PublishedMeeting]) -> Void { get { sync.learned } set { sync.learned = newValue } }
    var forgotten: @MainActor ([String]) -> Void { get { sync.forgotten } set { sync.forgotten = newValue } }
    /// The library that shows the meetings.
    var target: MeetingSyncTarget? { get { sync.target } set { sync.target = newValue } }

    private let remote: R2RemoteStorage
    private let credentials: R2CredentialStorage
    private let defaults: UserDefaults
    private let sync: MeetingSync

    private var retryTask: Task<Void, Never>?
    private var retryAttempt = 0
    private var pathMonitor: NWPathMonitor?
    private var activationObserver: NSObjectProtocol?
    private var flushRequestedWhileRunning = false
    private var fullCheckRequested = false
    private var polling: Task<Void, Never>?

    private static let backoffSeconds: [TimeInterval] = [5, 15, 60, 300]
    /// How often it looks for changes of other Macs.
    private static let pollInterval: TimeInterval = 180

    init(
        remote: R2RemoteStorage = LiveR2RemoteStorage(),
        credentials: R2CredentialStorage = KeychainR2CredentialStorage(),
        defaults: UserDefaults = .standard,
        queueStore: R2SyncQueueStore = R2SyncQueueStore(),
        meetingsRoot: URL = MeetingStore.meetingsRoot,
        folderStore: MeetingFolderStore = MeetingFolderStore(),
        mac: MacIdentity = .current,
        now: @escaping () -> Date = Date.init,
        downloadsAtOnce: Int = 6
    ) {
        self.remote = remote
        self.credentials = credentials
        self.defaults = defaults
        sync = MeetingSync(remote: remote, store: queueStore, meetingsRoot: meetingsRoot, folderStore: folderStore, mac: mac,
                           macName: { MacName.current(defaults) }, now: now, downloadsAtOnce: downloadsAtOnce)
        self.settings = R2SettingsStore.load(from: defaults)
        self.queue = sync.state
        macName = MacName.current(defaults)
        sync.stateChanged = { [weak self] state in if self?.queue != state { self?.queue = state } }
        refreshCredentialFlags()
    }

    deinit {
        retryTask?.cancel()
        polling?.cancel()
        pathMonitor?.cancel()
        if let activationObserver {
            NotificationCenter.default.removeObserver(activationObserver)
        }
    }

    var hooks: MeetingSyncHooks {
        MeetingSyncHooks(
            willChangeMeeting: { [weak self] id in self?.sync.willChange(id) },
            upsertMeeting: { [weak self] id in self?.enqueueUpsert(id) },
            willDeleteMeeting: { [weak self] id in if let self { try sync.willDelete(id, isOn: isOn) } },
            keptMeeting: { [weak self] id in self?.sync.keeps(id) },
            deleteMeeting: { [weak self] id in
                self?.sync.didDelete(id)
                self?.scheduleFlushIfEnabled()
            },
            foldersChanged: { [weak self] in self?.enqueueFoldersChanged() },
            deletedMeetings: { [weak self] in self?.sync.deletedMeetings ?? [] },
            recorder: { [weak self] record in self?.sync.recorder(of: record) ?? .thisMac },
            isOn: { [weak self] in self?.isOn ?? false },
            isShared: { [weak self] id in self?.sync.isShared(id) ?? false }
        )
    }

    var isOn: Bool { settings.enabled && isConfigured }

    /// Why the meetings do not reach the other Macs, when that needs the user.
    var trouble: String? {
        if needsReconfiguration { return "前の版の鍵は使えなくなりました。新しい鍵でつなぎ直してください。" }
        guard settings.enabled else { return nil }
        guard isConfigured else { return "つなぎ先の鍵がありません。つなぎ直してください。" }
        return errorPasses ? nil : lastError
    }

    func isRecordedElsewhere(_ record: MeetingRecord) -> Bool { sync.recorder(of: record) != .thisMac }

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

    /// Syncs at launch, when the network or the user is back, and every few minutes.
    func start() {
        if pathMonitor == nil {
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { [weak self] path in
                guard path.status == .satisfied else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.settings.enabled, self.isConfigured else { return }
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
                    guard let self, self.settings.enabled, self.isConfigured else { return }
                    await self.flush()
                }
            }
        }
        if polling == nil {
            polling = Task { [weak self] in
                while !Task.isCancelled {
                    await self?.flush()
                    try? await Task.sleep(for: .seconds(Self.pollInterval))
                }
            }
        }
    }

    // MARK: - Connection verification & credential management

    /// Parses a bucket-scoped or bucketless S3 Endpoint URL, verifies that the key
    /// can read and write there, and saves the credentials to Keychain on success. After a failure the
    /// ones saved before stay.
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
            // What failed with the old key works now, and its message goes.
            forgetError()
            retryAttempt = 0
            scheduleFlushIfEnabled()
        } catch {
            connectionState = .failed(Notice.reason(error))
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
        forgetError()
        retryTask?.cancel()
    }

    /// The user goes on with the stored key.
    func forgetFailedCheck() { if case .failed = connectionState { connectionState = .idle } }

    private func forgetError() {
        sync.forgetError()
        errorPasses = false
        needsAnotherKey = false
    }

    // MARK: - Sync queue & execution

    func enqueueUpsert(_ meetingId: String) {
        sync.changed(meetingId)
        scheduleFlushIfEnabled()
    }

    func enqueueFoldersChanged() {
        sync.foldersChanged()
        scheduleFlushIfEnabled()
    }

    /// Compares everything here with everything in the bucket.
    func checkEverything() {
        fullCheckRequested = true
        Task { await flush() }
    }

    /// nil goes back to the model.
    func renameMac(_ name: String?) {
        MacName.set(name ?? "", in: defaults)
        macName = MacName.current(defaults)
        sync.macRenamed()
        scheduleFlushIfEnabled()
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
        let isFull = fullCheckRequested
        fullCheckRequested = false
        defer { isSyncing = false }

        do {
            try await sync.run(config, isFull: isFull)
            errorPasses = false
            needsAnotherKey = false
            retryAttempt = 0
            if flushRequestedWhileRunning {
                flushRequestedWhileRunning = false
                Task { await flush() }
            }
        } catch {
            sync.failed(error)
            errorPasses = (error as? R2Error)?.passes == true
            needsAnotherKey = (error as? R2Error)?.isAboutTheKey == true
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
            guard !Task.isCancelled, let self, self.settings.enabled else { return }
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
}

private extension R2Error {
    /// The sync tries again by itself, and that is all it takes.
    var passes: Bool {
        switch self {
        case .network, .changedMeanwhile, .s3Error(500..., _): true
        default: false
        }
    }
}
