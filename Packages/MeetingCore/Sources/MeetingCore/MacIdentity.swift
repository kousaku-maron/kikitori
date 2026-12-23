import Foundation
import KikitoriR2
#if canImport(IOKit)
import IOKit
#endif

/// Which Mac this is, for the meetings that several Macs share.
public struct MacIdentity: Equatable {
    /// 16 letters and digits, made from the hardware and the macOS user and not kept in a file, so a
    /// Mac that Migration Assistant filled from another one still gets its own. They do not tell
    /// which Mac or whose it is.
    public let id: String
    /// What the IDs of the meetings recorded here end in.
    var code: String { String(id.prefix(4)) }

    init(id: String) { self.id = id }

    init(edition: AppEdition, hardware: String, user: uid_t) {
        let digest = R2Crypto.sha256(Data("\(edition.identifier)\0\(hardware)\0\(user)".utf8))
        // Neither 0, 1, l, nor o, which look alike.
        let letters = Array("23456789abcdefghijkmnpqrstuvwxyz")
        id = String(digest.prefix(16).map { letters[Int($0) % letters.count] })
    }

    public static let current = MacIdentity(edition: .current, hardware: AppEdition.trialDirectory?.path ?? hardwareID ?? savedID(), user: getuid())

    private static var hardwareID: String? {
        #if canImport(IOKit)
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        return IORegistryEntryCreateCFProperty(service, kIOPlatformUUIDKey as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
        #else
        return nil
        #endif
    }

    private static func savedID() -> String {
        let key = "mac.id"
        if let saved = UserDefaults.standard.string(forKey: key) { return saved }
        let new = UUID().uuidString
        UserDefaults.standard.set(new, forKey: key)
        return new
    }
}

/// What the other Macs call this one. The name in the system settings often holds that of a person, so
/// it starts as the model.
public enum MacName {
    static let key = "mac.name"

    public static func current(_ defaults: UserDefaults = .standard) -> String {
        cleaned(defaults.string(forKey: key) ?? "") ?? model
    }

    /// A blank name goes back to the model.
    public static func set(_ name: String, in defaults: UserDefaults = .standard) {
        if let name = cleaned(name) { defaults.set(name, forKey: key) } else { defaults.removeObject(forKey: key) }
    }

    private static func cleaned(_ name: String) -> String? {
        let line = name.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return line.isEmpty ? nil : String(line.prefix(40))
    }

    /// 「MacBook Air」, without the year and the chip.
    static let model: String = {
        #if canImport(IOKit)
        let product = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/product")
        guard product != 0 else { return "Mac" }
        defer { IOObjectRelease(product) }
        let data = IORegistryEntryCreateCFProperty(product, "product-name" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Data
        let name = data.map { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } ?? ""
        return cleaned(String(name.prefix { $0 != "(" })) ?? "Mac"
        #else
        return "Mac"
        #endif
    }()
}
