import Foundation

/// The released app, or the one built for development. They are two apps to macOS, and share no
/// meetings, settings, caches, or keychain items (README.md, 開発版と本番のアプリ).
public enum AppEdition: String {
    case release = "app.kikitori"
    case development = "app.kikitori.dev"

    public static let current = AppEdition(bundleIdentifier: Bundle.main.bundleIdentifier)

    /// Only the released app may touch the owner's real meetings, so anything else, such as a test
    /// or a bare binary, counts as development.
    init(bundleIdentifier: String?) {
        self = bundleIdentifier.flatMap(AppEdition.init) ?? .development
    }

    public var identifier: String { rawValue }

    /// What macOS calls the app, for example in the privacy settings.
    public var name: String {
        switch self {
        case .release: "kikitori"
        case .development: "kikitori Dev"
        }
    }

    /// The folder that `--data <folder>` gives one run of the development app. Two runs with a folder
    /// each are two Macs to each other (README.md, 2台の Mac を1台で試す).
    public static let trialDirectory: URL? = {
        let arguments = CommandLine.arguments
        guard current == .development, let flag = arguments.firstIndex(of: "--data"), flag + 1 < arguments.count else { return nil }
        return URL(fileURLWithPath: arguments[flag + 1], isDirectory: true)
    }()

    /// Holds the meetings, the folders, and the model.
    public var dataDirectory: URL {
        if self == .development, let trial = Self.trialDirectory { return trial }
        let name = switch self {
        case .release: "kikitori"
        case .development: "kikitori-dev"
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(name, isDirectory: true)
    }

    public var cacheDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(identifier, isDirectory: true)
    }

    public var temporaryDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(identifier, isDirectory: true)
    }

    public var r2KeychainService: String { identifier + ".r2" }
    public var webhookKeychainService: String { identifier + ".webhooks" }

    /// The released feed would replace a development build with the released app.
    public var updatesItself: Bool { self == .release }
}
