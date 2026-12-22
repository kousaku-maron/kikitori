import AppKit
import ApplicationServices
import SwiftUI

struct SettingsView: View {
    @State private var hasKey: Bool
    @AppStorage(AppTheme.key) private var theme = AppTheme.automatic
    @AppStorage(TextSize.key) private var textSize = TextSize.medium
    @AppStorage(TranscriptionSettings.modelKey) private var model = TranscriptionSettings.defaultModel
    @AppStorage(SpeakerNameSettings.namesKey) private var speakerNames = true
    @AppStorage(SpeakerNameSettings.screenReadingKey) private var screenReading = true
    @AppStorage(AudioRetention.key) private var audioRetention = AudioRetention.forever
    /// What a new choice deletes at once, until the user agrees to it.
    @State private var deleting: Deletion?
    @State private var askedRetention = AudioRetention.forever
    @State private var canReadMeet: Bool
    @State private var refusedBrowsers: [String]
    @State private var canCapture: Bool
    @State private var contentHeight: CGFloat = 700
    private static let width: CGFloat = 580

    private let installer: HaasModelInstaller
    @ObservedObject private var updates: Updates
    @ObservedObject private var library: MeetingLibrary
    @ObservedObject private var r2Sync: R2SyncService
    private let terms: TermBook
    private let edition: AppEdition

    @MainActor init(updates: Updates, library: MeetingLibrary, r2Sync: R2SyncService? = nil, terms: TermBook? = nil, edition: AppEdition = .current, hasKey: Bool = APIKeyStore.exists, installer: HaasModelInstaller? = nil, canReadMeet: Bool = MeetPageAccess.isAllowed,
         refusedBrowsers: [String] = MeetPageAccess.refusedBrowsers, canCapture: Bool = CGPreflightScreenCaptureAccess()) {
        self.updates = updates
        self.library = library
        self.r2Sync = r2Sync ?? R2SyncService()
        self.terms = terms ?? TermBook()
        self.edition = edition
        self.installer = installer ?? .shared
        _hasKey = State(initialValue: hasKey)
        _canReadMeet = State(initialValue: canReadMeet)
        _refusedBrowsers = State(initialValue: refusedBrowsers)
        _canCapture = State(initialValue: canCapture)
    }

    var body: some View {
        // As tall as the sections, or as the screen allows; large text needs more than some screens have.
        ScrollView {
            sections.background(GeometryReader { geometry in
                Color.clear.onChange(of: geometry.size.height, initial: true) { _, height in contentHeight = height }
            })
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: Self.width, height: min(contentHeight, (NSScreen.main?.visibleFrame.height ?? 800) - 60))
        .background(Theme.page)
        .onAppear { library.refresh() }
        .confirmsDeletion($deleting) { _ in
            audioRetention = askedRetention
            Task { await library.deleteExpiredAudio(askedRetention) }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            canReadMeet = MeetPageAccess.isAllowed
            refusedBrowsers = MeetPageAccess.refusedBrowsers
            canCapture = CGPreflightScreenCaptureAccess()
        }
    }

    private var sections: some View {
        VStack(alignment: .leading, spacing: Space.xxl) {
            Text("設定").type(.title).foregroundStyle(Theme.ink).accessibilityAddTraits(.isHeader)
            section("文字起こしのモデル") {
                ModelPicker(model: $model, installer: installer, hasKey: hasKey, saveKey: { key in
                    let saved = APIKeyStore.save(key)
                    hasKey = APIKeyStore.exists
                    return saved
                }, deleteKey: {
                    APIKeyStore.delete()
                    hasKey = false
                })
                // The check marks, not the fill, line up with the column.
                .padding(.horizontal, -Space.m)
            }
            section("用語") { TermsSection(book: terms, model: model) }
            section("Google Meet") {
                VStack(alignment: .leading, spacing: 2) {
                    Text("ミュートしている間の声は、文字にしません").type(.body).foregroundStyle(Theme.ink)
                    note("Meet のマイクのボタンを読みます。録音には残るので、会議の右クリックから、ミュート中も含めて清書し直せます。Meet の画面が見えないときは、文字にします。")
                }
                .fixedSize(horizontal: false, vertical: true)
                if !canReadMeet {
                    permission(.meetPage)
                } else if !refusedBrowsers.isEmpty {
                    permission(.meetPage, missing: "\(refusedBrowsers.joined(separator: "、")) で開いた Meet は読めません。")
                }
                divider
                toggle("話している人の名前を付ける", isOn: $speakerNames,
                       note: "予定から始めた Meet なら、会議の題名と、話さなかった参加者も入れます。自分で付けた題名は変えません。")
                divider
                toggle("カメラがオンの人も見分ける", isOn: $screenReading,
                       note: "カメラがオンの人が話せる間だけ、Meet のウィンドウを見て、マイクの印を読みます。顔は見分けず、画像は保存も送信もしません。")
                    .disabled(!speakerNames)
                if canReadMeet, speakerNames, screenReading, !canCapture { permission(.screenReading) }
            }
            section("音声") {
                VStack(alignment: .leading, spacing: Space.s) {
                    Text("音声を自動で削除").type(.body).foregroundStyle(Theme.ink)
                    Flow(spacing: Space.xs) {
                        chips("音声を自動で削除", AudioRetention.allCases, chosen: audioRetention, name: \.name, choose: choose)
                    }
                    // The first name, not its chip, lines up with the column.
                    .padding(.horizontal, -Space.m)
                    note("清書が終わった時から数えます。文字起こしは残り、音声は元に戻せません。最後まで清書できていない会議の音声は消しません。")
                }
                divider
                HStack {
                    Text("音声が使っている容量").type(.body).foregroundStyle(Theme.ink)
                    Spacer()
                    Text(sizeLabel(library.audioSize)).type(.body, digits: true).foregroundStyle(Theme.secondaryInk)
                }
                .accessibilityElement(children: .combine)
            }
            section("クラウド同期") {
                R2SettingsSection(sync: r2Sync)
            }
            section("表示") {
                HStack(spacing: Space.xs) {
                    Text("テーマ").type(.body).foregroundStyle(Theme.ink)
                    Spacer()
                    chips("テーマ", AppTheme.allCases, chosen: theme, name: \.name) { choice in
                        theme = choice
                        choice.apply()
                    }
                }
                HStack(spacing: Space.xs) {
                    Text("文字の大きさ").type(.body).foregroundStyle(Theme.ink)
                    Spacer()
                    chips("文字の大きさ", TextSize.allCases, chosen: textSize, name: \.name) { textSize = $0 }
                }
            }
            section(edition.updatesItself ? "更新" : "開発版") {
                if edition.updatesItself {
                    toggle("自動で更新を確かめる", isOn: $updates.checksAutomatically, note: updates.isBusy
                        ? "録音と清書が終わってから確かめます。"
                        : "起動したときと1日1回確かめます。録音中と清書中は、更新を入れません。")
                    divider
                }
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("バージョン \(updates.version)").type(.body, digits: true).foregroundStyle(Theme.ink)
                        if !edition.updatesItself { note("会議と設定は、本番の kikitori と別です。自動では更新しません。") }
                    }
                    Spacer(minLength: Space.l)
                    if edition.updatesItself {
                        Button("今すぐ確かめる", action: updates.check).buttonStyle(SurfaceButtonStyle()).disabled(!updates.canCheck)
                    }
                }
            }
        }
        .padding(.horizontal, 48).padding(.top, Space.l).padding(.bottom, 40)
        .frame(width: Self.width, alignment: .topLeading)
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

    private func chips<Choice: Identifiable & Equatable>(_ title: String, _ choices: [Choice], chosen: Choice, name: KeyPath<Choice, String>,
                                                         choose: @escaping (Choice) -> Void) -> some View {
        ForEach(choices) { choice in
            Button(choice[keyPath: name]) { choose(choice) }
                .buttonStyle(ChipStyle(isChosen: choice == chosen))
                .accessibilityLabel("\(title)、\(choice[keyPath: name])")
                .accessibilityAddTraits(choice == chosen ? .isSelected : [])
        }
    }

    private var divider: some View { Rectangle().fill(Theme.hairline).frame(height: 1) }

    private func note(_ text: String) -> some View {
        Text(text).type(.caption).foregroundStyle(Theme.faintInk).fixedSize(horizontal: false, vertical: true)
    }

    private func toggle(_ title: String, isOn: Binding<Bool>, note text: String? = nil) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).type(.body).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
                if let text { note(text) }
            }
        }
        .toggleStyle(SwitchStyle())
    }

    /// Says that a permission is missing, and leads to it.
    private func permission(_ step: SetupStep, missing: String = "まだ許可がありません。") -> some View {
        HStack(alignment: .top, spacing: Space.l) {
            Text(missing + step.settingsPath)
                .type(.caption).foregroundStyle(Theme.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("システム設定を開く") {
                let access = SystemSetupAccess()
                // Puts kikitori on the list there.
                if access.state(of: step) == .needed { Task { await access.request(step) } }
                access.openSettings(for: step)
            }
            .buttonStyle(SurfaceButtonStyle())
        }
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Space.m) {
            Eyebrow(text: title)
            content()
        }
    }
}
