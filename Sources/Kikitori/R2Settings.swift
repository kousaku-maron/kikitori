import Foundation
import KikitoriR2
import Security

/// Cloudflare R2 credentials stored in the login keychain, isolated per `AppEdition`.
/// Never logged or written to UserDefaults.
enum R2KeychainStore {
    enum Account: String, CaseIterable {
        case apiToken = "api-token"
        case accessKeyId = "s3-access-key-id"
        case secretAccessKey = "s3-secret-access-key"
    }

    private static func query(_ account: Account, service: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account.rawValue,
        ]
    }

    static func load(_ account: Account, service: String = AppEdition.current.r2KeychainService) -> String? {
        var item: CFTypeRef?
        var lookup = query(account, service: service)
        lookup[kSecReturnData as String] = true
        guard SecItemCopyMatching(lookup as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    static func exists(_ account: Account, service: String = AppEdition.current.r2KeychainService) -> Bool {
        SecItemCopyMatching(query(account, service: service) as CFDictionary, nil) == errSecSuccess
    }

    @discardableResult
    static func save(_ value: String, for account: Account, service: String = AppEdition.current.r2KeychainService) -> Bool {
        SecItemDelete(query(account, service: service) as CFDictionary)
        var item = query(account, service: service)
        item[kSecValueData as String] = Data(value.utf8)
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    static func delete(_ account: Account, service: String = AppEdition.current.r2KeychainService) {
        SecItemDelete(query(account, service: service) as CFDictionary)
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
    var accountName: String = ""
    var bucket: String = ""
    var jurisdiction: R2Jurisdiction = .default
    var customEndpoint: String = ""
    var useManualS3: Bool = false
    var tokenKind: R2TokenKind = .userToken
}

enum R2SettingsStore {
    static let enabledKey = "r2.enabled"
    static let accountIdKey = "r2.accountId"
    static let accountNameKey = "r2.accountName"
    static let bucketKey = "r2.bucket"
    static let jurisdictionKey = "r2.jurisdiction"
    static let customEndpointKey = "r2.customEndpoint"
    static let useManualS3Key = "r2.useManualS3"
    static let tokenKindKey = "r2.tokenKind"

    static func load(from defaults: UserDefaults = .standard) -> R2SettingsSnapshot {
        R2SettingsSnapshot(
            enabled: defaults.bool(forKey: enabledKey),
            accountId: defaults.string(forKey: accountIdKey) ?? "",
            accountName: defaults.string(forKey: accountNameKey) ?? "",
            bucket: defaults.string(forKey: bucketKey) ?? "",
            jurisdiction: defaults.string(forKey: jurisdictionKey).flatMap(R2Jurisdiction.init(rawValue:)) ?? .default,
            customEndpoint: defaults.string(forKey: customEndpointKey) ?? "",
            useManualS3: defaults.bool(forKey: useManualS3Key),
            tokenKind: defaults.string(forKey: tokenKindKey).flatMap(R2TokenKind.init(rawValue:)) ?? .userToken
        )
    }

    static func save(_ snapshot: R2SettingsSnapshot, to defaults: UserDefaults = .standard) {
        defaults.set(snapshot.enabled, forKey: enabledKey)
        defaults.set(snapshot.accountId, forKey: accountIdKey)
        defaults.set(snapshot.accountName, forKey: accountNameKey)
        defaults.set(snapshot.bucket, forKey: bucketKey)
        defaults.set(snapshot.jurisdiction.rawValue, forKey: jurisdictionKey)
        defaults.set(snapshot.customEndpoint, forKey: customEndpointKey)
        defaults.set(snapshot.useManualS3, forKey: useManualS3Key)
        defaults.set(snapshot.tokenKind.rawValue, forKey: tokenKindKey)
    }
}

/// Persistent sync queue saved atomically at `<dataDirectory>/r2-sync.json`.
struct R2SyncQueueState: Codable, Equatable {
    static let currentVersion = 1

    var version: Int = currentVersion
    var pendingUpserts: [String] = []
    var pendingDeletes: [String] = []
    var foldersDirty: Bool = false
    var indexDirty: Bool = false
    var lastSyncedAt: Date?
    var lastError: String?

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

    mutating func completeUpsert(_ meetingId: String) {
        pendingUpserts.removeAll { $0 == meetingId }
    }

    mutating func completeDelete(_ meetingId: String) {
        pendingDeletes.removeAll { $0 == meetingId }
    }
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
            return R2SyncQueueState()
        }
        return state
    }

    func save(_ state: R2SyncQueueState) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try R2JSON.makeEncoder(pretty: true).encode(state)
            try MeetingStore.writeAtomically(data, named: Self.fileName, in: directory)
        } catch {
            log.error("r2-sync.json save failed: \(String(describing: error), privacy: .public)")
        }
    }
}
