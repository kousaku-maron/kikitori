import CoreGraphics
import Foundation
import MeetingCore

/// Something that does not work until the user does something about it. Its category has a dot in the
/// sidebar, and its page says it at the top, with the one button that helps.
struct SettingsProblem: Equatable {
    enum Fix: Equatable {
        case startDownload(label: String)
        case allow(SetupStep)
        case saveTerms
        case turnOn(WebhookEndpoint.ID)
        case test(WebhookEndpoint.ID)
        case open(SettingsPage, label: String)

        var label: String {
            switch self {
            case .startDownload(let label), .open(_, let label): label
            case .allow: "システム設定を開く"
            case .saveTerms: "もう一度保存"
            case .turnOn: "オンに戻す"
            case .test: "テストを送る"
            }
        }
    }

    let page: SettingsPage
    let title: String
    var text = ""
    /// nil when the page itself is the way to fix it.
    var fix: Fix?
}

/// What macOS lets the app read of Google Meet.
struct MeetAccess: Equatable {
    var canReadPage = true
    /// The user chose in 録音の準備 to do without it.
    var isDeclined = false
    var refusedBrowsers: [String] = []
    var canCapture = true

    @MainActor static var current: MeetAccess {
        MeetAccess(canReadPage: MeetPageAccess.isAllowed, isDeclined: MeetPageAccess.isDeclined,
                   refusedBrowsers: MeetPageAccess.refusedBrowsers, canCapture: CGPreflightScreenCaptureAccess())
    }
}

extension SettingsProblem {
    static func model(_ state: HaasModelInstaller.State, bytes: Int) -> SettingsProblem? {
        switch state {
        case .absent:
            SettingsProblem(page: .model, title: "モデルがまだないので、文字にできません",
                            text: "ディスクを約 \(byteLabel(HaasModelInstaller.diskBytes)) 使います。",
                            fix: .startDownload(label: "ダウンロード（\(byteLabel(bytes))）"))
        case .paused:
            SettingsProblem(page: .model, title: "ダウンロードを一時停止しています", text: "終わるまで、文字にできません。", fix: .startDownload(label: "再開"))
        case .failed(let message):
            SettingsProblem(page: .model, title: "モデルを入れられませんでした", text: message, fix: .startDownload(label: "再開"))
        case .downloading, .checking, .preparing, .installed: nil
        }
    }

    /// One at a time: without the page, there are no people whose camera is on.
    static func meet(_ access: MeetAccess, readsScreen: Bool) -> SettingsProblem? {
        if !access.canReadPage {
            // The user knows, and a row on the page still leads to the permission.
            if access.isDeclined { return nil }
            return SettingsProblem(page: .category(.transcription), title: "Google Meet を読めません",
                                   text: "許可がないので、ミュートと名前が分かりません。\(SetupStep.meetPage.settingsPath)", fix: .allow(.meetPage))
        }
        guard readsScreen, !access.canCapture else { return nil }
        return SettingsProblem(page: .category(.transcription), title: "画面収録の許可がありません",
                               text: "カメラがオンの人を見分けられません。\(SetupStep.screenReading.settingsPath)", fix: .allow(.screenReading))
    }

    static func terms(_ error: Notice?) -> SettingsProblem? {
        error.map { SettingsProblem(page: .category(.dictionary), title: $0.title, text: $0.text, fix: .saveTerms) }
    }

    /// `trouble` is what `R2SyncService` says keeps the meetings from the other Macs.
    static func sync(_ trouble: String?) -> SettingsProblem? {
        guard let trouble else { return nil }
        let (title, text) = trouble.firstSentence
        return SettingsProblem(page: .sync, title: title, text: text)
    }

    /// `names` tells several receivers apart.
    static func webhooks(_ endpoints: [WebhookEndpoint], names: [WebhookEndpoint.ID: String] = [:], folders: [MeetingFolders.Folder] = [], syncIsOn: Bool) -> SettingsProblem? {
        func text(_ endpoint: WebhookEndpoint, _ text: String) -> String {
            [endpoints.count > 1 ? names[endpoint.id] ?? "" : "", text].filter { !$0.isEmpty }.joined(separator: "\n")
        }
        for endpoint in endpoints {
            guard let trouble = endpoint.trouble, let fix = fix(trouble, of: endpoint) else { continue }
            let (title, rest) = trouble.failure.reason.firstSentence
            return SettingsProblem(page: .webhooks, title: title, text: text(endpoint, rest), fix: fix)
        }
        for endpoint in endpoints where endpoint.isOn {
            guard let chosen = endpoint.folders, chosen.isDisjoint(with: folders.map(\.id)) else { continue }
            return SettingsProblem(page: .webhooks, title: chosen.isEmpty ? "フォルダを選んでいません" : "選んだフォルダが消されました",
                                   text: text(endpoint, "選び直すまで、何も知らせません。"), fix: .open(.webhook(endpoint.id), label: "フォルダを選ぶ"))
        }
        guard !syncIsOn, endpoints.contains(where: { $0.isOn && $0.events.contains(where: \.needsSync) }) else { return nil }
        let missing = WebhookEvent.allCases.filter(\.needsSync).map { "「\($0.name)」" }.joined()
        return SettingsProblem(page: .webhooks, title: "クラウド同期がオフです", text: "\(missing)は届きません。",
                               fix: .open(.sync, label: "同期を開く"))
    }

    /// nil when there is nothing to do: the user turned it off, or it goes on by itself.
    private static func fix(_ trouble: WebhookEndpoint.Trouble, of endpoint: WebhookEndpoint) -> Fix? {
        if trouble.failure == .status(410) { return .turnOn(endpoint.id) }
        guard endpoint.isOn else { return nil }
        switch trouble.failure {
        case .status(300..<400), .status(401), .status(403), .status(404), .insecure, .noAddress:
            return .open(.webhook(endpoint.id), label: "送り先を直す")
        case .offline where !trouble.gaveUp: return nil
        case .status, .timedOut, .unreachable, .offline, .notRunning: return .test(endpoint.id)
        }
    }
}

extension String {
    /// The first sentence without its 「。」, and what follows.
    var firstSentence: (String, String) {
        guard let end = firstIndex(of: "。") else { return (self, "") }
        return (String(self[..<end]), String(self[index(after: end)...]))
    }
}
