import Foundation
import MeetingCore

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
