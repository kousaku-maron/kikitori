import Foundation
import MeetingCore

/// The five parts of the settings, in the order of the sidebar. The raw value is what the settings store.
enum SettingsCategory: String, CaseIterable, Identifiable {
    case general, transcription, dictionary, storage, connections

    var id: Self { self }

    var name: String {
        switch self {
        case .general: "一般"
        case .transcription: "文字起こし"
        case .dictionary: "辞書"
        case .storage: "保存"
        case .connections: "連携"
        }
    }
}

/// A category, or a page that opens from a row of one.
enum SettingsPage: Hashable {
    case category(SettingsCategory)
    case model, sync, webhooks
    case webhook(WebhookEndpoint.ID)

    /// Where the back button leads. nil for a category.
    var parent: SettingsPage? {
        switch self {
        case .category: nil
        case .model: .category(.transcription)
        case .sync, .webhooks: .category(.connections)
        case .webhook: .webhooks
        }
    }

    var category: SettingsCategory {
        switch self {
        case .category(let category): category
        case .model: .transcription
        case .sync, .webhooks, .webhook: .connections
        }
    }

    var name: String {
        switch self {
        case .category(let category): category.name
        case .model: "モデル"
        case .sync: "クラウド同期"
        case .webhooks: "Webhook"
        case .webhook: "送り先の設定"
        }
    }
}

/// Which page the settings show. The rest of the app sets it before it opens the window, so that the
/// user lands on the setting that a message is about.
@MainActor
final class SettingsRoute: ObservableObject {
    static let shared = SettingsRoute()
    static let key = "settingsCategory"

    @Published private(set) var page: SettingsPage
    /// The page the user has just come back from, whose row takes the keyboard.
    private(set) var left: SettingsPage?
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        page = .category(defaults.string(forKey: Self.key).flatMap(SettingsCategory.init) ?? .general)
    }

    func open(_ page: SettingsPage) { show(page, from: nil) }

    func back() { if let parent = page.parent { show(parent, from: page) } }

    /// The next time, the window opens at the category.
    func windowClosed() { show(.category(page.category), from: nil) }

    private func show(_ next: SettingsPage, from left: SettingsPage?) {
        self.left = left
        page = next
        defaults.set(next.category.rawValue, forKey: Self.key)
    }
}
