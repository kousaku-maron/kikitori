import AppKit
import SwiftUI
import XCTest
@testable import Kikitori
@testable import MeetingCore

/// Settings with made-up meetings, values, and services, apart from everything on this Mac.
@MainActor
final class SettingsStage {
    @MainActor struct Setup {
        var updates = Updates(isReady: true, version: "0.2.0（260）")
        var edition = AppEdition.release
        var access = MeetAccess()
        var installer: HaasModelInstaller?
        var terms: TermBook?
        var sync: R2SyncService?
        var webhooks: WebhookService?
    }

    /// The settings, and over them the strip with the buttons of the window.
    static let window = CGSize(width: SettingsView.size.width, height: SettingsView.size.height + 28)

    let library: MeetingLibrary
    let defaults: UserDefaults
    let route: SettingsRoute
    private let directory: URL
    private let suite = "kikitori-settings-\(UUID().uuidString)"

    init(in directory: URL) throws {
        self.directory = directory
        library = try DesignSnapshots.sampleLibrary(in: directory.appendingPathComponent("library")).0
        try Data(count: 48_000_000).write(to: library.items[1].folder.appendingPathComponent(MeetingStore.micFileName))
        library.refresh()
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        route = SettingsRoute(defaults: defaults)
    }

    func end() { defaults.removePersistentDomain(forName: suite) }

    /// With `page`, a window of its own that stays there.
    func view(at page: SettingsPage? = nil, _ setup: Setup) -> some View {
        var route = self.route
        if let page {
            route = SettingsRoute(defaults: defaults)
            route.open(page)
        }
        let empty = directory.appendingPathComponent(UUID().uuidString)
        return SettingsView(
            updates: setup.updates, library: library,
            r2Sync: setup.sync ?? R2SyncService(credentials: InMemoryCredentials(), defaults: defaults, queueStore: R2SyncQueueStore(directory: empty)),
            webhooks: setup.webhooks ?? WebhookService(store: WebhookStore(directory: empty), addresses: InMemoryWebhookAddresses()),
            terms: setup.terms ?? TermBook(store: TermStore(directory: empty)),
            edition: setup.edition, installer: setup.installer ?? HaasModelInstaller(state: .installed), access: setup.access, route: route)
            .defaultAppStorage(defaults)
    }
}

/// What VoiceOver finds in a window, which is also what a user can find there.
@MainActor
struct Screen {
    struct Element {
        let object: NSObject
        let role: String, label: String, value: String

        var isOn: Bool { value == "1" }
        var isSelected: Bool { object.value(forKey: "isAccessibilitySelected") as? Bool ?? false }
        var isEnabled: Bool { object.value(forKey: "isAccessibilityEnabled") as? Bool ?? false }
        func press() {
            object.perform(NSSelectorFromString("accessibilityPerformPress"))
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        }
    }

    let window: NSWindow

    init(_ view: some View, size: CGSize? = nil) {
        window = DesignSnapshots.host(view, size: size ?? SettingsStage.window, dark: false)
        // SwiftUI describes its views only while something like VoiceOver asks.
        NSApp.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
    }

    func close() {
        window.orderOut(nil)
        NSApp.accessibilitySetValue(false, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
    }

    var elements: [Element] {
        func walk(_ object: NSObject) -> [Element] {
            func text(_ key: String) -> String {
                guard object.responds(to: Selector(key)), let value = object.value(forKey: key) else { return "" }
                return "\(value)"
            }
            let children = object.responds(to: Selector(("accessibilityChildren"))) ? object.value(forKey: "accessibilityChildren") as? [NSObject] ?? [] : []
            return [Element(object: object, role: text("accessibilityRole"), label: text("accessibilityLabel"), value: text("accessibilityValue"))] + children.flatMap(walk)
        }
        return window.contentView.map(walk) ?? []
    }

    var fields: [NSTextField] {
        func walk(_ view: NSView) -> [NSTextField] { (view as? NSTextField).flatMap { $0.isEditable ? [$0] : nil } ?? view.subviews.flatMap(walk) }
        return window.contentView.map(walk) ?? []
    }

    func type(_ text: String, into field: NSTextField) {
        window.makeFirstResponder(field)
        (window.firstResponder as? NSTextView)?.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    }

    func press(_ label: String) { elements.first { $0.role == "AXButton" && $0.label == label }?.press() }

    /// The first whose words start with `words`.
    func find(_ words: String) -> Element? { elements.first { $0.label.hasPrefix(words) || $0.value.hasPrefix(words) } }
}

@MainActor
final class SettingsTests: XCTestCase {
    private var directory: URL!
    private var stage: SettingsStage!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-settings-\(UUID().uuidString)")
        stage = try SettingsStage(in: directory)
    }

    override func tearDown() async throws {
        stage.end()
        NSApplication.shared.appearance = nil
        try? FileManager.default.removeItem(at: directory)
    }

    /// Everything that could be set or read when the settings were one long page (v0.10), and where it is.
    func testNoSettingIsLost() throws {
        let receivers = try DesignSnapshots.sampleWebhooks(in: directory.appendingPathComponent("webhooks"), [nil, nil])
        let ids = receivers.state.endpoints.map(\.id)
        let syncing = try DesignSnapshots.sampleSync(in: directory.appendingPathComponent("sync"))
        let terms = try DesignSnapshots.sampleTerms(3, in: directory.appendingPathComponent("terms"))
        let everything = SettingsStage.Setup(terms: terms, sync: syncing, webhooks: receivers)
        func loading(_ state: HaasModelInstaller.State) -> SettingsStage.Setup { .init(installer: HaasModelInstaller(state: state, receivedBytes: 1000)) }
        let expected: [(SettingsPage, SettingsStage.Setup, [String])] = [
            (.category(.general), everything, ["テーマ、自動", "テーマ、ライト", "テーマ、ダーク", "文字の大きさ、小", "文字の大きさ、中", "文字の大きさ、大",
                                               "自動で更新を確かめる", "バージョン 0.2.0", "今すぐ確かめる"]),
            (.category(.transcription), everything, ["モデル, Haas-ja-v1.5", "話している人の名前を付ける", "カメラがオンの人も見分ける"]),
            (.model, everything, ["Haas-ja-v1.5", "ダウンロード済み", "モデルを削除"]),
            (.model, loading(.absent), ["ダウンロード（717 MB）"]),
            (.model, loading(.downloading), ["一時停止", "ダウンロードの進み"]),
            (.model, loading(.paused), ["再開", "モデルを削除"]),
            (.category(.dictionary), everything, ["足す用語の書き方", "足す用語の読み", "Haasの書き方", "Haasの読み", "Haas を削除"]),
            (.category(.storage), everything, ["清書のあと、音声を自動で削除", "音声の容量, 48 MB"]),
            (.category(.connections), everything, ["クラウド同期, ほかの Mac や CLI、エージェントから会議を使えます。, オン", "Webhook"]),
            (.sync, everything, ["同期する, 文字起こし", "この Mac の名前", "MacBook Air", "今すぐ同期", "鍵を替える", "接続を外す"]),
            (.webhooks, everything, ["https://hooks.example.com/••••••", "https://agent.example.net:8443/••••••", "最後に送れた時刻",
                                     "https://hooks.example.com/•••••• にテストを送る", "足す送り先の URL", "足す送り先のラベル"]),
            (.webhook(ids[0]), everything, ["ラベル", "対象、すべての会議", "対象、選んだフォルダだけ", "アップロード完了", "内容の変更", "フォルダの移動", "会議の削除", "清書完了", "https://hooks.example.com/•••••• の URL",
                                            "https://hooks.example.com/•••••• の署名の鍵", "鍵をコピー", "鍵を消す", "https://hooks.example.com/•••••• を削除"]),
            (.webhook(ids[1]), everything, ["署名の鍵を作ってコピー"]),
        ]
        for (page, setup, settings) in expected {
            let screen = Screen(stage.view(at: page, setup))
            defer { screen.close() }
            for setting in settings { XCTAssertNotNil(screen.find(setting), "\(setting) on \(page): \(screen.elements.map { [$0.label, $0.value] })") }
        }
    }

    func testTheSwitchOfTheSyncComesWithTheConnection() throws {
        let page = Screen(stage.view(at: .sync, .init()))
        defer { page.close() }
        XCTAssertNil(page.find("同期する"))
        XCTAssertNotNil(page.find("文字起こし、題名、参加者の名前"))
        XCTAssertNotNil(page.find("Cloudflare R2 につなぐ"))
    }

    func testTheValuesOfOlderVersionsAreReadAndChangedInPlace() throws {
        for (key, value) in ["theme": "dark", "textSize": "large", "audioRetention": "month"] { stage.defaults.set(value, forKey: key) }
        for key in ["speakerNames", "speakerScreenReading"] { stage.defaults.set(false, forKey: key) }

        let general = Screen(stage.view(at: .category(.general), .init()))
        defer { general.close() }
        XCTAssertEqual(general.find("テーマ、ダーク")?.isSelected, true)
        XCTAssertEqual(general.find("文字の大きさ、大")?.isSelected, true)
        general.find("テーマ、ライト")?.press()
        general.find("文字の大きさ、小")?.press()
        XCTAssertEqual(stage.defaults.string(forKey: "theme"), "light")
        XCTAssertEqual(NSApp.appearance?.name, .aqua, "a theme shows at once")
        XCTAssertEqual(stage.defaults.string(forKey: "textSize"), "small")

        let transcription = Screen(stage.view(at: .category(.transcription), .init()))
        defer { transcription.close() }
        XCTAssertEqual(transcription.find("話している人の名前を付ける")?.isOn, false)
        XCTAssertEqual(transcription.find("カメラがオンの人も見分ける")?.isEnabled, false, "it is part of the names")
        transcription.find("話している人の名前を付ける")?.press()
        XCTAssertEqual(stage.defaults.object(forKey: "speakerNames") as? Bool, true)
        XCTAssertEqual(transcription.find("カメラがオンの人も見分ける")?.isOn, false, "turning on the names keeps the user's choice here")
        transcription.find("カメラがオンの人も見分ける")?.press()
        XCTAssertEqual(stage.defaults.object(forKey: "speakerScreenReading") as? Bool, true)

        let storage = Screen(stage.view(at: .category(.storage), .init()))
        defer { storage.close() }
        XCTAssertNotNil(storage.elements.first { $0.role == "AXButton" && $0.value == "30日後" })
    }

    func testNothingChosenMeansTheDocumentedDefaults() {
        let general = Screen(stage.view(at: .category(.general), .init()))
        defer { general.close() }
        XCTAssertEqual(general.find("テーマ、自動")?.isSelected, true)
        XCTAssertEqual(general.find("文字の大きさ、中")?.isSelected, true)
        XCTAssertEqual(general.find("自動で更新を確かめる")?.isOn, true)
        let transcription = Screen(stage.view(at: .category(.transcription), .init()))
        defer { transcription.close() }
        XCTAssertEqual(transcription.find("話している人の名前を付ける")?.isOn, true)
        XCTAssertEqual(transcription.find("カメラがオンの人も見分ける")?.isOn, true)
        let storage = Screen(stage.view(at: .category(.storage), .init()))
        defer { storage.close() }
        XCTAssertNotNil(storage.elements.first { $0.role == "AXButton" && $0.value == "しない" })
    }

    // MARK: - Where the settings open

    func testAMessageOpensTheSettingItIsAbout() {
        for (notice, page) in [(Notice.cannotReadMute, SettingsPage.category(.transcription)), (.whileRecording(TranscriptionError.missingModel), .model)] {
            let screen = Screen(NoticeBanner(notice: notice, settings: stage.route), size: CGSize(width: 700, height: 120))
            defer { screen.close() }
            screen.find("設定を開く")?.press()
            XCTAssertEqual(stage.route.page, page)
        }
    }

    func testTheWindowOpensAtTheLastCategoryAlsoAfterARestart() {
        XCTAssertEqual(stage.route.page, .category(.general))
        stage.route.open(.webhook(UUID()))
        stage.route.back()
        XCTAssertEqual(stage.route.page, .webhooks)
        stage.route.windowClosed()
        XCTAssertEqual(stage.route.page, .category(.connections))
        XCTAssertEqual(SettingsRoute(defaults: stage.defaults).page, .category(.connections))
        stage.defaults.set("gone in a later version", forKey: SettingsRoute.key)
        XCTAssertEqual(SettingsRoute(defaults: stage.defaults).page, .category(.general))
    }

    // MARK: - What needs the user

    func testAProblemIsMarkedInTheSidebarAndToldOnItsPageWithOneButton() {
        stage.route.open(.category(.general))
        let screen = Screen(stage.view(.init(installer: HaasModelInstaller(state: .absent))))
        defer { screen.close() }
        func marked() -> [String] { screen.elements.filter { $0.value == "対応が要ります" }.map(\.label) }
        XCTAssertEqual(marked(), ["文字起こし"])
        XCTAssertNil(screen.find("ダウンロード"))
        stage.route.open(.model)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertNotNil(screen.find("モデルがまだないので、文字にできません"))
        XCTAssertEqual(screen.elements.filter { $0.label.hasPrefix("ダウンロード") }.count, 1)
    }

    func testNothingIsMarkedWhileAllIsWellOrTheUserChoseSo() throws {
        let off = try DesignSnapshots.sampleSync(in: directory.appendingPathComponent("off"), isConnected: false)
        for setup in [SettingsStage.Setup(), .init(sync: off), .init(access: MeetAccess(canReadPage: false, isDeclined: true)), .init(access: MeetAccess(refusedBrowsers: ["Safari"])),
                      .init(installer: HaasModelInstaller(state: .downloading, receivedBytes: 1000))] {
            let screen = Screen(stage.view(at: .category(.transcription), setup))
            defer { screen.close() }
            XCTAssertNil(screen.find("対応が要ります"))
        }
        // The way to the permission stays, without a mark.
        let declined = Screen(stage.view(at: .category(.transcription), .init(access: MeetAccess(canReadPage: false, isDeclined: true))))
        defer { declined.close() }
        XCTAssertNotNil(declined.find("システム設定を開く"))
    }

    func testThePermissionsAreAskedForOneAtATime() {
        XCTAssertEqual(SettingsProblem.meet(MeetAccess(canReadPage: false, canCapture: false), readsScreen: true)?.fix, .allow(.meetPage))
        XCTAssertEqual(SettingsProblem.meet(MeetAccess(canCapture: false), readsScreen: true)?.fix, .allow(.screenReading))
        XCTAssertNil(SettingsProblem.meet(MeetAccess(canCapture: false), readsScreen: false), "not needed without the setting")
        XCTAssertNotNil(SettingsProblem.meet(MeetAccess(canReadPage: false), readsScreen: false), "muting is read without the names too")
    }

    func testAWebhookThatDoesNotArriveIsAProblemWithTheRightWayOut() {
        func endpoint(_ failure: WebhookFailure?, isOn: Bool = true, gaveUp: Bool = false, events: Set<WebhookEvent> = [.uploaded]) -> WebhookEndpoint {
            WebhookEndpoint(id: UUID(), registeredAt: Date(), isOn: isOn, events: events, trouble: failure.map { .init(failure: $0, gaveUp: gaveUp) })
        }
        func fix(_ endpoint: WebhookEndpoint, syncIsOn: Bool = true) -> SettingsProblem.Fix? { SettingsProblem.webhooks([endpoint], syncIsOn: syncIsOn)?.fix }
        let refused = endpoint(.status(401)), down = endpoint(.status(503)), gone = endpoint(.status(410), isOn: false), offline = endpoint(.offline, gaveUp: true)
        XCTAssertEqual(fix(refused), .open(.webhook(refused.id), label: "送り先を直す"))
        XCTAssertEqual(fix(down), .test(down.id))
        XCTAssertEqual(fix(gone), .turnOn(gone.id))
        XCTAssertEqual(fix(offline), .test(offline.id))
        XCTAssertNil(fix(endpoint(.offline)), "it is sent again by itself")
        XCTAssertNil(fix(endpoint(.status(503), isOn: false)), "the user turned it off")
        XCTAssertNil(fix(endpoint(nil)))
        XCTAssertEqual(fix(endpoint(nil), syncIsOn: false), .open(.sync, label: "同期を開く"))
        XCTAssertNil(fix(endpoint(nil, events: [.transcribed]), syncIsOn: false), "this one does not need the sync")
    }

    func testALabelStandsForTheReceiverWithItsHostBelow() throws {
        let receivers = try DesignSnapshots.sampleWebhooks(in: directory.appendingPathComponent("labelled"), [.status(401), nil], labels: ["議事録の要約"])
        let id = receivers.state.endpoints[0].id
        let list = Screen(stage.view(at: .webhooks, .init(webhooks: receivers)))
        defer { list.close() }
        for words in ["議事録の要約, https://hooks.example.com/••••••", "議事録の要約 にテストを送る", "https://agent.example.net:8443/•••••• にテストを送る"] {
            XCTAssertNotNil(list.find(words), "\(words): \(list.elements.map { [$0.label, $0.value] })")
        }
        XCTAssertNotNil(list.elements.first { ($0.label + $0.value).contains("議事録の要約\nURL と署名の鍵を確かめてください。") }, "the banner names it: \(list.elements.map { [$0.label, $0.value] })")
        let page = Screen(stage.view(at: .webhook(id), .init(webhooks: receivers)))
        defer { page.close() }
        for words in ["議事録の要約 の URL", "議事録の要約 の署名の鍵", "議事録の要約 を削除", "https://hooks.example.com/••••••"] {
            XCTAssertNotNil(page.find(words), "\(words): \(page.elements.map { [$0.label, $0.value] })")
        }
        page.press("議事録の要約 を削除")
        XCTAssertEqual(page.window.attachedSheet.map { $0.contentView.map(texts) ?? [] }?.contains("議事録の要約 を削除します"), true)
    }

    func testTheFoldersOfAReceiverAreChosenByName() throws {
        let receivers = try DesignSnapshots.sampleWebhooks(in: directory.appendingPathComponent("folders"), [nil])
        let id = receivers.state.endpoints[0].id
        let (first, second) = (stage.library.folders.folders[0], stage.library.folders.folders[1])
        let page = Screen(stage.view(at: .webhook(id), .init(webhooks: receivers)))
        defer { page.close() }
        func toggle(_ name: String) throws -> Screen.Element { try XCTUnwrap(page.find(name), "\(name): \(page.elements.map { [$0.label, $0.value] })") }
        XCTAssertNil(page.find(first.name), "all meetings need no folder")
        try toggle("対象、選んだフォルダだけ").press()
        XCTAssertEqual(receivers.state.endpoints[0].folders, [])
        XCTAssertNotNil(page.find("フォルダを選ぶまで、何も知らせません。"))
        try toggle(first.name).press()
        try toggle(second.name).press()
        XCTAssertEqual(receivers.state.endpoints[0].folders, [first.id, second.id])
        try toggle(second.name).press()
        XCTAssertEqual(receivers.state.endpoints[0].folders, [first.id])

        stage.library.updateFolders { $0.delete(first.id) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertEqual(receivers.state.endpoints[0].folders, [first.id], "not all meetings instead")
        try toggle("消されたフォルダ").press()
        XCTAssertEqual(receivers.state.endpoints[0].folders, [])
        try toggle("対象、すべての会議").press()
        XCTAssertNil(receivers.state.endpoints[0].folders)
    }

    func testAReceiverWithoutALivingFolderIsAProblem() {
        func endpoint(_ folders: Set<String>?, isOn: Bool = true) -> WebhookEndpoint { WebhookEndpoint(id: UUID(), registeredAt: Date(), isOn: isOn, events: [.uploaded], folders: folders) }
        func problem(_ endpoint: WebhookEndpoint) -> SettingsProblem? { SettingsProblem.webhooks([endpoint], folders: [.init(id: "f-1", name: "Folder A")], syncIsOn: true) }
        let gone = endpoint(["f-0"])
        XCTAssertEqual(problem(gone)?.title, "選んだフォルダが消されました")
        XCTAssertEqual(problem(gone)?.fix, .open(.webhook(gone.id), label: "フォルダを選ぶ"))
        XCTAssertEqual(problem(endpoint([]))?.title, "フォルダを選んでいません")
        for fine in [endpoint(nil), endpoint(["f-1", "f-0"]), endpoint(["f-0"], isOn: false)] { XCTAssertNil(problem(fine)) }
    }

    func testAReceiverIsAddedWithItsLabelByTheButton() throws {
        let webhooks = WebhookService(store: WebhookStore(directory: directory.appendingPathComponent("new")), addresses: InMemoryWebhookAddresses())
        let screen = Screen(stage.view(at: .webhooks, .init(webhooks: webhooks)))
        defer { screen.close() }
        XCTAssertNil(screen.find("送り先を足す"), "there is nothing to add yet")
        screen.type("https://hooks.example.com/a", into: try XCTUnwrap(screen.fields.first))
        screen.type("議事録の要約", into: try XCTUnwrap(screen.fields.last))
        XCTAssertEqual(webhooks.state.endpoints.count, 0)
        screen.press("送り先を足す")
        XCTAssertEqual(webhooks.state.endpoints.map(\.label), ["議事録の要約"])
        XCTAssertEqual(screen.fields.map(\.stringValue), ["", ""])
    }

    private func texts(in view: NSView) -> [String] { ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap(texts) }

    func testTheSyncIsAProblemOnlyWhenTheUserCanHelp() throws {
        let readOnly = try DesignSnapshots.sampleSync(in: directory.appendingPathComponent("read-only"), failing: .notAllowed(.write))
        XCTAssertEqual(SettingsProblem.sync(readOnly.trouble)?.title, "この鍵には書き込みの権限がありません")
        readOnly.settings.enabled = false
        XCTAssertNil(readOnly.trouble, "the user turned it off")
        let offline = try DesignSnapshots.sampleSync(in: directory.appendingPathComponent("offline"), remote: RefusingRemote(error: .network("offline")))
        Task { await offline.flush() }
        while offline.lastError == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertNil(offline.trouble, "it goes on when the network is back")
    }

    func testTermsThatCouldNotBeSavedAreSavedByTheButton() throws {
        let place = directory.appendingPathComponent("unsaved")
        try Data().write(to: place)
        let book = TermBook(store: TermStore(directory: place))
        book.update { $0.add(Term(written: "Haas")!) }
        let screen = Screen(stage.view(at: .category(.dictionary), .init(terms: book)))
        defer { screen.close() }
        try FileManager.default.removeItem(at: place)
        screen.find("もう一度保存")?.press()
        XCTAssertEqual(TermStore(directory: place).load().terms.map(\.written), ["Haas"])
        XCTAssertNil(screen.find("対応が要ります"))
    }

    func testHundredsOfTermsAreSearchedAndANewOneShowsAtTheTop() throws {
        let few = Screen(stage.view(at: .category(.dictionary), .init(terms: try DesignSnapshots.sampleTerms(9, in: directory.appendingPathComponent("few")))))
        defer { few.close() }
        XCTAssertNil(few.find("用語を探す"))
        let book = try DesignSnapshots.sampleTerms(500, in: directory.appendingPathComponent("many"))
        let screen = Screen(stage.view(at: .category(.dictionary), .init(terms: book)))
        defer { screen.close() }
        XCTAssertNotNil(screen.find("Haasの書き方"))
        XCTAssertNil(screen.find("用語 499の書き方"), "only what is near the window is made")
        XCTAssertNotNil(screen.find("用語を探す"))
        let search = try XCTUnwrap(screen.fields.first { $0.stringValue.isEmpty && $0.frame.width < 200 })
        screen.type("ヨウゴ499", into: search)
        XCTAssertNotNil(screen.find("用語 499の書き方"))
        XCTAssertNil(screen.find("Haasの書き方"))
        screen.type("霧笛", into: try XCTUnwrap(screen.fields.first { $0 !== search }))
        screen.press("用語を足す")
        XCTAssertNotNil(screen.find("霧笛の書き方"), "what was looked for must not hide it")
        XCTAssertEqual(book.list.terms.first?.written, "霧笛")
    }
}
