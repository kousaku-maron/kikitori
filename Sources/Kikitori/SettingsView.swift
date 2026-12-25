import AppKit
import MeetingCore
import SwiftUI

/// The settings: five categories on the left, and on the right one page, with one setting on each line.
/// Whatever is set once is a page further in. The window keeps its size, and only the right side scrolls.
struct SettingsView: View {
    static let size = CGSize(width: 760, height: 540)
    /// On both sides of a page.
    static let margin: CGFloat = 40
    private static let sidebarWidth: CGFloat = 176

    @ObservedObject var route: SettingsRoute
    @ObservedObject private var updates: Updates
    @ObservedObject private var library: MeetingLibrary
    @ObservedObject private var r2Sync: R2SyncService
    @ObservedObject private var webhooks: WebhookService
    @ObservedObject private var terms: TermBook
    @ObservedObject private var installer: HaasModelInstaller
    @ObservedObject private var navigation = KeyboardNavigation.shared
    @AppStorage(SpeakerNameSettings.namesKey) private var speakerNames = true
    @AppStorage(SpeakerNameSettings.screenReadingKey) private var screenReading = true
    @State private var access: MeetAccess
    /// What the user looks for in the dictionary.
    @State private var query = ""
    @FocusState private var focus: SettingsFocus?
    @Environment(\.dismiss) private var dismiss
    private let edition: AppEdition

    @MainActor init(updates: Updates, library: MeetingLibrary, r2Sync: R2SyncService? = nil, webhooks: WebhookService? = nil, terms: TermBook? = nil,
                    edition: AppEdition = .current, installer: HaasModelInstaller? = nil, access: MeetAccess? = nil, route: SettingsRoute? = nil) {
        self.updates = updates
        self.library = library
        self.r2Sync = r2Sync ?? R2SyncService()
        self.webhooks = webhooks ?? WebhookService()
        self.terms = terms ?? TermBook()
        self.edition = edition
        self.installer = installer ?? .shared
        self.route = route ?? .shared
        _access = State(initialValue: access ?? .current)
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(Theme.hairline).frame(width: 1).ignoresSafeArea()
            page.id(route.page).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background(Theme.page)
        // The window is one sheet of paper, up to its top.
        .containerBackground(Theme.page, for: .window)
        .toolbarBackground(.hidden, for: .windowToolbar)
        .toolbar(removing: .title)
        // The menus of the app have no command to close a window.
        .background { Button("設定を閉じる") { dismiss() }.keyboardShortcut("w").opacity(0).accessibilityHidden(true).focusable(false) }
        .takesKeyboard(if: route.page.parent == nil) { focus = .sidebar }
        .onAppear {
            library.refresh()
            webhooks.readAddresses()
        }
        .onDisappear(perform: route.windowClosed)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in access = .current }
    }

    // MARK: - The sidebar

    private var sidebar: some View {
        VStack(spacing: 2) {
            ForEach(SettingsCategory.allCases) { category in
                let isChosen = route.page.category == category
                Button {
                    route.open(.category(category))
                    focus = .sidebar
                } label: {
                    HStack(spacing: Space.s) {
                        Text(category.name).type(.body, strong: isChosen).foregroundStyle(isChosen ? Theme.ink : Theme.secondaryInk).lineLimit(1)
                        Spacer(minLength: 0)
                        if needsHelp(category) { Circle().fill(Theme.ink).frame(width: 7, height: 7) }
                    }
                }
                .buttonStyle(CategoryFace(isChosen: isChosen))
                .focusRing(isChosen && focus == .sidebar && navigation.isActive, radius: Radius.field)
                .focusable(false)
                .help(needsHelp(category) ? "対応が要ります" : "")
                .accessibilityLabel(category.name)
                .accessibilityValue(needsHelp(category) ? "対応が要ります" : "")
                .accessibilityAddTraits(isChosen ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Space.m).padding(.top, Space.l)
        .frame(width: Self.sidebarWidth)
        .focusable()
        .focused($focus, equals: .sidebar)
        .focusEffectDisabled()
        .onKeyPress(keys: [.upArrow, .downArrow]) { press in
            let all = SettingsCategory.allCases
            let next = all.firstIndex(of: route.page.category)! + (press.key == .upArrow ? -1 : 1)
            if all.indices.contains(next) { route.open(.category(all[next])) }
            return .handled
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("設定の分類")
    }

    private struct CategoryFace: ButtonStyle {
        let isChosen: Bool
        @State private var hovering = false

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .padding(.horizontal, Space.m).frame(minHeight: Size.control)
                .background(RoundedRectangle(cornerRadius: Radius.field, style: .continuous).fill(isChosen ? Theme.fill : hovering ? Theme.hover : .clear))
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }

    // MARK: - The page

    @ViewBuilder private var page: some View {
        if route.page == .category(.dictionary) {
            VStack(alignment: .leading, spacing: Space.m) {
                heading.padding(.horizontal, Self.margin).padding(.top, Space.l)
                DictionaryPage(book: terms, query: $query)
            }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.m) {
                    heading
                    content
                }
                .padding(.horizontal, Self.margin).padding(.top, Space.l).padding(.bottom, Space.xxl)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            SettingsTitle(page: route.page, focus: $focus, back: route.back) {
                if route.page == .category(.dictionary), terms.list.terms.count >= DictionaryPage.many || !query.isEmpty {
                    TermSearch(query: $query, count: terms.list.terms.count)
                }
            }
            // The connection to the bucket says itself what is wrong, next to the button that helps.
            if route.page != .sync, let problem = problem(on: route.page) { SettingsProblemBanner(problem: problem, fix: fix) }
        }
        // A page takes the keyboard to its way back, and gives it to its row on the way out.
        .takesKeyboard(if: route.page.parent != nil || route.left != nil) { focus = route.left.map { .row($0) } ?? .back }
    }

    @ViewBuilder private var content: some View {
        switch route.page {
        case .category(.general): GeneralSettings(updates: updates, edition: edition)
        case .category(.transcription):
            TranscriptionPage(installer: installer, access: access, modelProblem: problem(on: .model), focus: $focus, open: route.open, allow: allow)
        case .category(.dictionary): EmptyView()
        case .category(.storage): StorageSettings(library: library)
        case .category(.connections):
            ConnectionSettings(sync: r2Sync, webhooks: webhooks, syncProblem: problem(on: .sync), webhookProblem: problem(on: .webhooks), focus: $focus, open: route.open)
        case .model: ModelPage(installer: installer)
        case .sync: R2SettingsSection(sync: r2Sync)
        case .webhooks: WebhooksPage(webhooks: webhooks, folders: library.folders.folders, focus: $focus, open: route.open)
        case .webhook(let id): WebhookPage(webhooks: webhooks, id: id, folders: library.folders.folders, syncIsOn: r2Sync.isOn, close: route.back)
        }
    }

    // MARK: - What needs the user

    private var problems: [SettingsProblem] {
        [SettingsProblem.model(installer.state, bytes: installer.totalBytes),
         .meet(access, readsScreen: speakerNames && screenReading),
         .terms(terms.error),
         .sync(r2Sync.trouble),
         .webhooks(webhooks.state.endpoints, names: webhooks.names, folders: library.folders.folders, syncIsOn: r2Sync.isOn)].compactMap { $0 }
    }

    private func problem(on page: SettingsPage) -> SettingsProblem? { problems.first { $0.page == page } }
    private func needsHelp(_ category: SettingsCategory) -> Bool { problems.contains { $0.page.category == category } }

    private func fix(_ fix: SettingsProblem.Fix) {
        switch fix {
        case .startDownload: installer.start()
        case .allow(let step): allow(step)
        case .saveTerms: terms.update { _ in }
        case .turnOn(let id): webhooks.setOn(true, id)
        case .test(let id): Task { await webhooks.testAndTell(id) }
        case .open(let page, _): route.open(page)
        }
    }

    private func allow(_ step: SetupStep) {
        let access = SystemSetupAccess()
        // Puts kikitori on the list there.
        if access.state(of: step) == .needed { Task { await access.request(step) } }
        access.openSettings(for: step)
    }
}
