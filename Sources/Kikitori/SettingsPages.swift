import MeetingCore
import SwiftUI

struct GeneralSettings: View {
    @ObservedObject var updates: Updates
    let edition: AppEdition
    @AppStorage(AppTheme.key) private var theme = AppTheme.automatic
    @AppStorage(TextSize.key) private var textSize = TextSize.medium

    var body: some View {
        SettingsRows {
            SettingsRow(title: "テーマ") {
                SettingsChips(title: "テーマ", choices: AppTheme.allCases, chosen: theme, name: \.name) { choice in
                    theme = choice
                    choice.apply()
                }
            }
            SettingsRow(title: "文字の大きさ") {
                SettingsChips(title: "文字の大きさ", choices: TextSize.allCases, chosen: textSize, name: \.name) { textSize = $0 }
            }
            if edition.updatesItself {
                SettingsToggle(title: "自動で更新を確かめる", note: updates.isBusy ? "録音と清書が終わってから確かめます。" : nil, isOn: $updates.checksAutomatically)
            }
            SettingsRow(title: "バージョン \(updates.version)",
                        note: edition.updatesItself ? nil : "開発版です。会議と設定は、本番の kikitori と別です。自動では更新しません。") {
                if edition.updatesItself {
                    Button("今すぐ確かめる", action: updates.check).buttonStyle(SurfaceButtonStyle()).disabled(!updates.canCheck)
                }
            }
        }
    }
}

struct TranscriptionPage: View {
    @ObservedObject var installer: HaasModelInstaller
    let access: MeetAccess
    let modelProblem: SettingsProblem?
    let focus: FocusState<SettingsFocus?>.Binding
    let open: (SettingsPage) -> Void
    let allow: (SetupStep) -> Void
    @AppStorage(SpeakerNameSettings.namesKey) private var speakerNames = true
    @AppStorage(SpeakerNameSettings.screenReadingKey) private var screenReading = true

    var body: some View {
        SettingsRows {
            SettingsPageRow(page: .model, note: modelProblem?.title, value: model, focus: focus, open: open)
            SettingsToggle(title: "話している人の名前を付ける", note: "Google Meet で使えます。", isOn: $speakerNames)
            SettingsToggle(title: "カメラがオンの人も見分ける", note: "画面のマイクの印だけを読みます。画像は残しません。", isOn: $screenReading)
                .disabled(!speakerNames)
                .padding(.leading, Space.l)
            if !access.canReadPage, access.isDeclined {
                permission("Google Meet を読む許可", "いまは使っていません。ミュートと名前を読むのに要ります。")
            } else if access.canReadPage, !access.refusedBrowsers.isEmpty {
                permission("\(access.refusedBrowsers.joined(separator: "、")) の Meet を読めません", "")
            }
        }
    }

    private var model: String {
        switch installer.state {
        case .installed: HaasModel.title
        case .downloading: "ダウンロード中…"
        case .checking, .preparing: "準備中…"
        case .absent, .paused, .failed: "要確認"
        }
    }

    /// Not a problem: the user chose so, or may use another browser.
    private func permission(_ title: String, _ note: String) -> some View {
        SettingsRow(title: title, note: note + SetupStep.meetPage.settingsPath) {
            Button("システム設定を開く") { allow(.meetPage) }.buttonStyle(SurfaceButtonStyle())
        }
    }
}

struct ModelPage: View {
    @ObservedObject var installer: HaasModelInstaller

    var body: some View {
        SettingsRows {
            VStack(alignment: .leading, spacing: Space.m) {
                SettingsRow(title: HaasModel.title, note: "日本語の音声を、この Mac の中だけで文字にします。") {
                    switch installer.state {
                    case .absent: value("まだありません")
                    case .installed: value("ダウンロード済み")
                    case .downloading: Button("一時停止", action: installer.pause).buttonStyle(SurfaceButtonStyle())
                    case .paused, .checking, .preparing, .failed: EmptyView()
                    }
                }
                if installer.isWorking || installer.showsProgress {
                    VStack(alignment: .leading, spacing: Space.s) {
                        if installer.showsProgress { HaasProgress(installer: installer) }
                        SettingsNote(installer.isWorking ? installer.status : installer.received)
                    }
                }
            }
            if canRemove { HaasRemoveButton(installer: installer, label: "モデルを削除…").buttonStyle(SurfaceButtonStyle(kind: .plain)) }
        }
    }

    private func value(_ text: String) -> some View { Text(text).type(.body).foregroundStyle(Theme.secondaryInk) }

    private var canRemove: Bool {
        switch installer.state {
        case .installed, .paused, .failed: true
        case .absent, .downloading, .checking, .preparing: false
        }
    }
}

struct StorageSettings: View {
    @ObservedObject var library: MeetingLibrary
    @AppStorage(AudioRetention.key) private var audioRetention = AudioRetention.forever
    /// What a new choice deletes at once, until the user agrees to it.
    @State private var deleting: Deletion?
    @State private var askedRetention = AudioRetention.forever

    var body: some View {
        SettingsRows {
            SettingsRow(title: "清書のあと、音声を自動で削除", note: "文字起こしは残ります。消した音声は、元に戻せません。") {
                SettingsMenu(title: "清書のあと、音声を自動で削除", choices: AudioRetention.allCases, chosen: audioRetention, name: \.name, choose: choose)
            }
            SettingsRow(title: "音声の容量") {
                Text(sizeLabel(library.audioSize)).type(.body, digits: true).foregroundStyle(Theme.secondaryInk)
            }
            .accessibilityElement(children: .combine)
        }
        .confirmsDeletion($deleting) { _ in
            audioRetention = askedRetention
            Task { await library.deleteExpiredAudio(askedRetention) }
        }
    }

    /// Asks first when the choice deletes audio that is there now.
    private func choose(_ choice: AudioRetention) {
        Task {
            let expired = await library.expiredAudio(choice)
            if expired.isEmpty {
                audioRetention = choice
            } else {
                askedRetention = choice
                deleting = Deletion(.audio, of: expired)
            }
        }
    }
}

struct ConnectionSettings: View {
    @ObservedObject var sync: R2SyncService
    @ObservedObject var webhooks: WebhookService
    let syncProblem: SettingsProblem?
    let webhookProblem: SettingsProblem?
    let focus: FocusState<SettingsFocus?>.Binding
    let open: (SettingsPage) -> Void

    var body: some View {
        SettingsRows {
            SettingsPageRow(page: .sync, note: syncProblem?.title ?? "ほかの Mac や CLI、エージェントから会議を使えます。",
                            value: syncProblem != nil ? "要確認" : sync.isOn ? "オン" : "オフ", focus: focus, open: open)
            SettingsPageRow(page: .webhooks, note: webhookProblem?.title ?? "会議の出来事を、エージェントに知らせます。",
                            value: webhookProblem != nil ? "要確認" : count == 0 ? "なし" : "\(count) 件", focus: focus, open: open)
        }
    }

    private var count: Int { webhooks.state.endpoints.count }
}
