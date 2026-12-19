import AppKit

/// Light, dark, or as the system is. The raw value is what the settings store.
enum AppTheme: String, CaseIterable, Identifiable {
    case automatic, light, dark

    static let key = "theme"
    static func current(in defaults: UserDefaults = .standard) -> AppTheme {
        defaults.string(forKey: key).flatMap(AppTheme.init) ?? .automatic
    }

    var id: Self { self }

    var name: String {
        switch self {
        case .automatic: "自動"
        case .light: "ライト"
        case .dark: "ダーク"
        }
    }

    /// Sets it for the whole app, so that no window, menu, or dialog can miss it.
    @MainActor func apply() {
        NSApplication.shared.appearance = switch self {
        case .automatic: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}
