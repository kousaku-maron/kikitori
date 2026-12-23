import Foundation
import KikitoriR2

/// Cloudflare R2 credentials stored in the login keychain, isolated per `AppEdition`.
/// Never logged or written to UserDefaults.
enum R2KeychainStore {
    enum Account: String, CaseIterable {
        case accessKeyId = "s3-access-key-id"
        case secretAccessKey = "s3-secret-access-key"
        /// Kept solely to detect and remove legacy API-token configurations.
        case legacyApiToken = "api-token"
    }

    static func load(_ account: Account, service: String = AppEdition.current.r2KeychainService) -> String? {
        Keychain.load(account.rawValue, service: service).flatMap { String(data: $0, encoding: .utf8) }
    }

    static func exists(_ account: Account, service: String = AppEdition.current.r2KeychainService) -> Bool {
        Keychain.exists(account.rawValue, service: service)
    }

    @discardableResult
    static func save(_ value: String, for account: Account, service: String = AppEdition.current.r2KeychainService) -> Bool {
        Keychain.save(Data(value.utf8), for: account.rawValue, service: service)
    }

    static func delete(_ account: Account, service: String = AppEdition.current.r2KeychainService) {
        Keychain.delete(account.rawValue, service: service)
    }

    static func deleteAll(service: String = AppEdition.current.r2KeychainService) {
        for account in Account.allCases {
            delete(account, service: service)
        }
    }
}

/// Non-secret Cloudflare R2 configuration persisted in `UserDefaults`.
struct R2SettingsSnapshot: Equatable {
    var enabled: Bool = false
    var accountId: String = ""
    var bucket: String = ""
    var jurisdiction: R2Jurisdiction = .default
    var endpoint: String = ""
    var usesLegacyAPIToken: Bool = false

    /// Display URL shown in the settings field.
    var displayEndpoint: String {
        if !endpoint.isEmpty { return endpoint }
        return jurisdiction.endpoint(accountId: accountId)?.absoluteString ?? ""
    }
}

enum R2SettingsStore {
    static let enabledKey = "r2.enabled"
    static let accountIdKey = "r2.accountId"
    static let bucketKey = "r2.bucket"
    static let jurisdictionKey = "r2.jurisdiction"
    static let customEndpointKey = "r2.customEndpoint"
    static let tokenKindKey = "r2.tokenKind"
    static let bucketScopedTokenKind = "manual_s3"

    static func load(from defaults: UserDefaults = .standard) -> R2SettingsSnapshot {
        let tokenKind = defaults.string(forKey: tokenKindKey)
        let usesLegacy = (tokenKind == "user" || tokenKind == "account")
        return R2SettingsSnapshot(
            enabled: defaults.bool(forKey: enabledKey),
            accountId: defaults.string(forKey: accountIdKey) ?? "",
            bucket: defaults.string(forKey: bucketKey) ?? "",
            jurisdiction: defaults.string(forKey: jurisdictionKey).flatMap(R2Jurisdiction.init(rawValue:)) ?? .default,
            endpoint: defaults.string(forKey: customEndpointKey) ?? "",
            usesLegacyAPIToken: usesLegacy
        )
    }

    static func save(_ snapshot: R2SettingsSnapshot, to defaults: UserDefaults = .standard) {
        defaults.set(snapshot.enabled, forKey: enabledKey)
        defaults.set(snapshot.accountId, forKey: accountIdKey)
        defaults.set(snapshot.bucket, forKey: bucketKey)
        defaults.set(snapshot.jurisdiction.rawValue, forKey: jurisdictionKey)
        defaults.set(snapshot.endpoint, forKey: customEndpointKey)
        if snapshot.usesLegacyAPIToken {
            // Preserve legacy marker until user reconfigures or deletes credentials.
            if defaults.string(forKey: tokenKindKey) == nil {
                defaults.set("user", forKey: tokenKindKey)
            }
        } else if !snapshot.bucket.isEmpty || !snapshot.endpoint.isEmpty || !snapshot.accountId.isEmpty {
            defaults.set(bucketScopedTokenKind, forKey: tokenKindKey)
        } else {
            defaults.removeObject(forKey: tokenKindKey)
        }
    }
}

/// What this Mac knows of the bucket that the Macs share. A version up to 0.10 kept none of it.
struct R2SharedState: Codable, Equatable {
    struct Meeting: Codable, Equatable {
        /// File name → ETag, as this Mac and the bucket last had them in common.
        var etags: [String: String]
        /// The ID of the Mac that recorded it, as index.json has it.
        var recordedBy: String?
        /// The ETags of what these files were before, for a meeting that version 0.10 may have too.
        var past: Set<String>?
    }

    struct Unsettled: Codable, Equatable {
        var etags: [String: String]
        var since: Date
    }

    struct FoldersToWrite: Codable, Equatable {
        /// What folders.json said when `new` was made.
        var old: MeetingFolders
        var new: MeetingFolders
    }

    /// What all of this is about; nil before the first sync.
    var bucket: String?
    /// The index.json that this Mac has taken in, all of it.
    var indexEtag: String?
    var foldersEtag: String?
    /// folders.json as this Mac and the bucket last had it in common.
    var folders: MeetingFolders?
    /// The folders of this Mac that were sent without hearing yet that they arrived.
    var foldersSent: MeetingFolders?
    /// What goes into this Mac's folders.json, until it is there.
    var foldersToWrite: FoldersToWrite?
    var meetings: [String: Meeting] = [:]
    /// The meetings here that another Mac recorded.
    var copies: Set<String> = []
    /// The meetings with a mark in this bucket.
    var marked: Set<String> = []
    /// The meetings of which some files may be in the bucket and others not yet, with the ETags that
    /// the files have there once they arrive.
    var sending: [String: [String: String]] = [:]
    /// The names of the Macs, by ID.
    var macs: [String: String] = [:]
    /// The meetings whose files do not match index.json, as while another Mac writes them.
    var unsettled: [String: Unsettled] = [:]
    /// The files that this version cannot read.
    var refused: [String: [String: String]] = [:]
    var lastFullCheck: Date?
}

/// Persistent sync queue saved atomically at `<dataDirectory>/r2-sync.json`.
struct R2SyncQueueState: Codable, Equatable {
    static let currentVersion = 1

    var version: Int = currentVersion
    var pendingUpserts: [String] = []
    /// The meetings deleted here that the webhooks still have to hear about.
    var pendingDeletes: [String] = []
    /// The ones of which the folder is about to go. One that is there without this was put back.
    var deleting: Set<String> = []
    var foldersDirty: Bool = false
    /// Whether index.json may not say yet what this Mac wrote.
    var indexDirty: Bool = false
    var lastSyncedAt: Date?
    var lastError: String?
    /// What is in the bucket, or gone from it, but not yet so in index.json. nil when there is none.
    var unindexed: R2Publication?
    var shared = R2SharedState()
    /// The file was broken, and this Mac has not looked at everything since.
    var wasLost = false
    /// The same for the buckets that this Mac used before, by name.
    var others: [String: R2SharedState] = [:]

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        pendingUpserts = try container.decode([String].self, forKey: .pendingUpserts)
        pendingDeletes = try container.decode([String].self, forKey: .pendingDeletes)
        deleting = try container.decodeIfPresent(Set<String>.self, forKey: .deleting) ?? []
        foldersDirty = try container.decode(Bool.self, forKey: .foldersDirty)
        indexDirty = try container.decode(Bool.self, forKey: .indexDirty)
        lastSyncedAt = try container.decodeIfPresent(Date.self, forKey: .lastSyncedAt)
        lastError = try container.decodeIfPresent(String.self, forKey: .lastError)
        unindexed = try container.decodeIfPresent(R2Publication.self, forKey: .unindexed)
        // Without it the next sync looks at everything again.
        shared = (try? container.decodeIfPresent(R2SharedState.self, forKey: .shared)) ?? R2SharedState()
        wasLost = try container.decodeIfPresent(Bool.self, forKey: .wasLost) ?? false
        others = (try? container.decodeIfPresent([String: R2SharedState].self, forKey: .others)) ?? [:]
    }

    var hasPendingWork: Bool {
        !pendingUpserts.isEmpty || !pendingDeletes.isEmpty || foldersDirty || indexDirty
    }

    var pendingCount: Int {
        let count = pendingUpserts.count + pendingDeletes.count + (foldersDirty ? 1 : 0)
        if count == 0 && indexDirty { return 1 }
        return count
    }

    mutating func enqueueUpsert(_ meetingId: String) {
        pendingDeletes.removeAll { $0 == meetingId }
        if !pendingUpserts.contains(meetingId) {
            pendingUpserts.append(meetingId)
            pendingUpserts.sort()
        }
        indexDirty = true
    }

    mutating func enqueueDelete(_ meetingId: String) {
        deleting.insert(meetingId)
        unindexed?.uploaded.removeAll { $0.id == meetingId }
        pendingUpserts.removeAll { $0 == meetingId }
        if !pendingDeletes.contains(meetingId) {
            pendingDeletes.append(meetingId)
            pendingDeletes.sort()
        }
        indexDirty = true
    }

    mutating func enqueueFoldersChanged() {
        foldersDirty = true
        indexDirty = true
    }

    mutating func sent(_ meeting: PublishedMeeting) {
        unindexed = unindexed ?? R2Publication()
        unindexed?.uploaded.removeAll { $0.id == meeting.id }
        unindexed?.uploaded.append(meeting)
    }

    /// `isFirst` is false when the meeting was never in the bucket, or another Mac deleted it first.
    mutating func completeDelete(_ meetingId: String, isFirst: Bool) {
        pendingDeletes.removeAll { $0 == meetingId }
        guard isFirst else { return }
        unindexed = unindexed ?? R2Publication()
        unindexed?.deleted.append(meetingId)
    }
}

/// What a reader of the bucket finds changed, once index.json says so too.
struct R2Publication: Codable, Equatable {
    var uploaded: [PublishedMeeting] = []
    var deleted: [String] = []
}

struct R2SyncQueueStore {
    static let fileName = "r2-sync.json"

    static var defaultDirectory: URL { AppEdition.current.dataDirectory }

    let directory: URL
    var file: URL { directory.appendingPathComponent(Self.fileName) }

    init(directory: URL = Self.defaultDirectory) {
        self.directory = directory
    }

    func load() -> R2SyncQueueState {
        guard let data = try? Data(contentsOf: file),
              let state = try? R2JSON.makeDecoder().decode(R2SyncQueueState.self, from: data),
              state.version == R2SyncQueueState.currentVersion else {
            var state = R2SyncQueueState()
            state.wasLost = FileManager.default.fileExists(atPath: file.path)
            return state
        }
        return state
    }

    /// Whether it is on disk now.
    @discardableResult
    func save(_ state: R2SyncQueueState) -> Bool {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try R2JSON.makeEncoder(pretty: false).encode(state)
            try MeetingStore.writeAtomically(data, named: Self.fileName, in: directory)
            return true
        } catch {
            log.error("r2-sync.json save failed: \(String(describing: error), privacy: .public)")
            return false
        }
    }
}
