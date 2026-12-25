import AppKit
import MeetingCore
import SwiftUI

/// The receivers, and the line to add one to.
struct WebhooksPage: View {
    @ObservedObject var webhooks: WebhookService
    let folders: [MeetingFolders.Folder]
    let focus: FocusState<SettingsFocus?>.Binding
    let open: (SettingsPage) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            SettingsNote("会議の出来事を、登録した URL に知らせます。送るのは会議とフォルダの ID、出来事の種類だけで、題名や会話は送りません。")
            ForEach(webhooks.state.endpoints) { endpoint in
                let name = webhooks.name(of: endpoint.id)
                SettingsRows {
                    Toggle(isOn: Binding(get: { endpoint.isOn }, set: { webhooks.setOn($0, endpoint.id) })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(name).type(.body, strong: true).foregroundStyle(Theme.ink)
                            if endpoint.label != nil, let url = webhooks.maskedURLs[endpoint.id] {
                                Text(url).type(.caption).foregroundStyle(Theme.faintInk)
                            }
                        }
                        .lineLimit(1).truncationMode(.middle)
                    }
                    .toggleStyle(SwitchStyle())
                    HStack(spacing: Space.l) {
                        status(endpoint)
                        Spacer(minLength: 0)
                        let isTesting = webhooks.testing.contains(endpoint.id)
                        Button(isTesting ? "送っています…" : "テストを送る") { Task { await webhooks.testAndTell(endpoint.id) } }
                            .buttonStyle(SurfaceButtonStyle()).disabled(isTesting)
                            .accessibilityLabel("\(name) にテストを送る")
                    }
                    SettingsPageRow(page: .webhook(endpoint.id), note: target(endpoint), value: events(endpoint.events), focus: focus, open: open)
                }
            }
            NewWebhookRow(webhooks: webhooks)
        }
    }

    @ViewBuilder private func status(_ endpoint: WebhookEndpoint) -> some View {
        if let trouble = endpoint.trouble {
            SettingsWarning(statusText(trouble, of: endpoint))
        } else {
            SettingsNote(endpoint.lastSentAt.map { "最後に送れた時刻 \(meetingDate($0))" } ?? "まだ送っていません")
        }
    }

    private func statusText(_ trouble: WebhookEndpoint.Trouble, of endpoint: WebhookEndpoint) -> String {
        let next = trouble.failure == .status(410) ? "オフにしました。"
            : trouble.gaveUp ? "約1日たったので、あきらめた知らせがあります。"
            : webhooks.state.deliveries.contains { $0.id.endpoint == endpoint.id && $0.attempts > 0 } ? "あとで送り直します。" : ""
        return trouble.failure.reason + next
    }

    /// nil when it is about all meetings.
    private func target(_ endpoint: WebhookEndpoint) -> String? {
        guard let chosen = endpoint.folders else { return nil }
        let names = folders.filter { chosen.contains($0.id) }.map { "「\($0.name)」" }.joined()
        return names.isEmpty ? "対象のフォルダがありません" : "\(names)の会議だけ"
    }

    private func events(_ events: Set<WebhookEvent>) -> String {
        switch events.count {
        case 0: "知らせない"
        case 1: events.first!.name
        default: "\(events.count) 種類"
        }
    }
}

/// What one receiver is told, and its URL and key. Both show only while they are typed, and only
/// another one can take their place.
struct WebhookPage: View {
    @ObservedObject var webhooks: WebhookService
    let id: WebhookEndpoint.ID
    let folders: [MeetingFolders.Folder]
    let syncIsOn: Bool
    let close: () -> Void
    @State private var isRemoving = false
    @State private var copied = false
    @State private var keyError: WebhookInputError?

    var body: some View {
        let endpoint = webhooks.state.endpoints.first { $0.id == id }
        let chosen = endpoint?.events ?? []
        VStack(alignment: .leading, spacing: Space.xl) {
            section("ラベル") { WebhookLabelField(webhooks: webhooks, id: id) }
            section("対象") { WebhookTarget(folders: folders, chosen: endpoint?.folders) { webhooks.setFolders($0, id) } }
            section("知らせる出来事") {
                SettingsRows {
                    ForEach(WebhookEvent.allCases) { event in
                        SettingsToggle(title: event.name, note: note(event, isLimited: endpoint?.folders != nil),
                                       isOn: Binding(get: { chosen.contains(event) }, set: { _ in webhooks.setEvents(chosen.symmetricDifference([event]), id) }))
                    }
                }
            }
            section("URL") {
                Text(webhooks.maskedURLs[id] ?? "送り先").type(.body).foregroundStyle(Theme.ink).lineLimit(1).truncationMode(.middle)
                WebhookField(label: "\(name) の URL", prompt: "別の URL に変える") { typed throws(WebhookInputError) in
                    try webhooks.replaceURL(of: id, with: typed)
                }
            }
            section("署名の鍵") {
                HStack(spacing: Space.l) {
                    Text(isSigned ? "••••••" : "なし（なくても送れます）").type(.body).foregroundStyle(Theme.ink)
                    Spacer(minLength: 0)
                    if isSigned {
                        Button(copied ? "コピーしました" : "鍵をコピー") { webhooks.key(of: id).map(copy) }
                        Button("鍵を消す") { setKey(nil) }
                    } else {
                        Button("作ってコピー") {
                            let key = WebhookKey()
                            if setKey(key) { copy(key.text) }
                        }
                        .accessibilityLabel("署名の鍵を作ってコピー")
                    }
                }
                .buttonStyle(SurfaceButtonStyle(kind: .plain))
                WebhookField(label: "\(name) の署名の鍵", prompt: isSigned ? "別の鍵に変える" : "鍵を貼る（whsec_…）", isSecret: true) { typed throws(WebhookInputError) in
                    try webhooks.replaceKey(of: id, with: WebhookKey(typed))
                    (copied, keyError) = (false, nil)
                }
                if let keyError { SettingsWarning(keyError.description) }
            }
            Button("送り先を削除…") { isRemoving = true }
                .buttonStyle(SurfaceButtonStyle(kind: .plain))
                .accessibilityLabel("\(name) を削除")
        }
        .confirmationDialog("\(name) を削除します", isPresented: $isRemoving) {
            Button("削除") {
                close()
                webhooks.remove(id)
            }
            .keyboardShortcut("d", modifiers: .command)
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("URL と署名の鍵を消し、まだ送っていない知らせも送りません。\n元に戻せません。")
        }
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            Eyebrow(text: title)
            content()
        }
    }

    private func note(_ event: WebhookEvent, isLimited: Bool) -> String? {
        let notes = [event == .moved && isLimited ? "選んだフォルダに入った時と、出た時に届きます。" : nil,
                     event.needsSync && !syncIsOn ? "クラウド同期がオンのときに届きます。" : nil].compactMap { $0 }
        return notes.isEmpty ? nil : notes.joined(separator: "\n")
    }

    private var name: String { webhooks.name(of: id) }
    private var isSigned: Bool { webhooks.signed.contains(id) }

    @discardableResult
    private func setKey(_ key: WebhookKey?) -> Bool {
        copied = false
        do throws(WebhookInputError) {
            try webhooks.replaceKey(of: id, with: key)
            keyError = nil
            return true
        } catch {
            keyError = error
            return false
        }
    }

    private func copy(_ key: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        // Clipboard managers leave out what is marked so (nspasteboard.org).
        pasteboard.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        pasteboard.setString(key, forType: .string)
        copied = true
        AccessibilityNotification.Announcement("署名の鍵をコピーしました").post()
    }
}

/// All meetings, or those of some folders.
private struct WebhookTarget: View {
    private enum Kind: String, CaseIterable, Identifiable {
        case all = "すべての会議", some = "選んだフォルダだけ"
        var id: Self { self }
    }

    let folders: [MeetingFolders.Folder]
    let chosen: Set<MeetingFolders.Folder.ID>?
    let choose: (Set<MeetingFolders.Folder.ID>?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            SettingsChips(title: "対象", choices: Kind.allCases, chosen: chosen == nil ? .all : .some, name: \.rawValue) { kind in
                if (kind == .all) != (chosen == nil) { choose(kind == .all ? nil : []) }
            }
            .padding(.vertical, Space.xs)
            if let chosen {
                let gone = chosen.subtracting(folders.map(\.id))
                if folders.isEmpty, gone.isEmpty {
                    SettingsNote("フォルダがまだありません。会議の一覧で作ると、ここで選べます。")
                } else {
                    if chosen.isEmpty { SettingsWarning("フォルダを選ぶまで、何も知らせません。") }
                    SettingsRows {
                        ForEach(folders) { folder in
                            SettingsToggle(title: folder.name, isOn: Binding(get: { chosen.contains(folder.id) }, set: { _ in choose(chosen.symmetricDifference([folder.id])) }))
                        }
                        if !gone.isEmpty {
                            SettingsToggle(title: "消されたフォルダ", note: "このフォルダのことは、もう何も知らせません。", isOn: Binding(get: { true }, set: { _ in choose(chosen.subtracting(gone)) }))
                        }
                    }
                }
            }
        }
    }
}

extension WebhookService {
    /// The labels, and the masked URLs of those without one.
    var names: [WebhookEndpoint.ID: String] {
        state.endpoints.reduce(into: maskedURLs) { names, endpoint in names[endpoint.id] = endpoint.label ?? names[endpoint.id] }
    }

    func name(of id: WebhookEndpoint.ID) -> String { names[id] ?? "送り先" }

    /// Empty without one.
    func label(of id: WebhookEndpoint.ID) -> String { state.endpoints.first { $0.id == id }?.label ?? "" }

    /// Tests, and says to VoiceOver how it went.
    func testAndTell(_ id: WebhookEndpoint.ID) async {
        await test(id)
        guard let now = state.endpoints.first(where: { $0.id == id }) else { return }
        AccessibilityNotification.Announcement(now.trouble?.failure.reason ?? "テストが届きました").post()
    }
}

/// One line to type or paste into. Return or a click elsewhere takes it, and it is empty again; what
/// was wrong with it stands below. Esc empties it.
private struct WebhookField: View {
    let label: String
    let prompt: String
    var isSecret = false
    let take: (String) throws(WebhookInputError) -> Void
    @State private var typed = ""
    @State private var error: WebhookInputError?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            WebhookText(label: label, prompt: prompt, isSecret: isSecret, text: $typed)
                .focused($focused)
                .onSubmit(commit)
                .onExitCommand { (typed, error) = ("", nil) }
                .modifier(WebhookLine(isTyping: focused))
            if let error { SettingsWarning(error.description) }
        }
        .onChange(of: focused) { if !focused { commit() } }
        .onChange(of: typed) { if !typed.isEmpty { error = nil } }
    }

    private func commit() {
        guard !typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        do throws(WebhookInputError) {
            try take(typed)
            (typed, error) = ("", nil)
        } catch {
            self.error = error
            AccessibilityNotification.Announcement(error.description).post()
        }
    }
}

/// Return goes from the URL to its label, and from there adds the receiver and starts the next one, as
/// with a new term. A click elsewhere adds it too.
private struct NewWebhookRow: View {
    private enum Field { case url, label }

    let webhooks: WebhookService
    @State private var url = ""
    @State private var label = ""
    @State private var error: WebhookInputError?
    @FocusState private var focus: Field?

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            HStack(spacing: Space.m) {
                WebhookText(label: "足す送り先の URL", prompt: "＋ 送り先の URL を足す", text: $url).focused($focus, equals: .url)
                WebhookText(label: "足す送り先のラベル", prompt: "ラベル（任意）", text: $label).focused($focus, equals: .label)
                // Its place stays without it, so that the label does not move.
                ZStack {
                    if hasURL {
                        Button {
                            commit()
                            focus = .url
                        } label: { Image(systemName: "return").type(.icon).foregroundStyle(Theme.faintInk) }
                            .buttonStyle(IconButtonStyle())
                            .help("送り先を足す").accessibilityLabel("送り先を足す")
                    }
                }
                .frame(width: 28)
            }
            .onSubmit(submit)
            .onExitCommand { (url, label, error) = ("", "", nil) }
            .modifier(WebhookLine(isTyping: focus != nil))
            if let error { SettingsWarning(error.description) }
        }
        .onChange(of: focus) { old, new in
            // Between the two fields there may be a moment without focus.
            if old != nil, new == nil { DispatchQueue.main.async { if focus == nil { commit() } } }
        }
        .onChange(of: url) { if !url.isEmpty { error = nil } }
        .onDisappear(perform: commit)
    }

    private var hasURL: Bool { !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func submit() {
        if focus == .url {
            if hasURL, take({ () throws(WebhookInputError) in try webhooks.check(newURL: url) }) { focus = .label }
        } else {
            commit()
            focus = .url
        }
    }

    private func commit() {
        guard hasURL, take({ () throws(WebhookInputError) in try webhooks.add(url: url, label: label) }) else { return }
        (url, label) = ("", "")
        AccessibilityNotification.Announcement("送り先を足しました").post()
    }

    /// Whether the URL was good; if not, says why.
    private func take(_ step: () throws(WebhookInputError) -> Void) -> Bool {
        do throws(WebhookInputError) {
            try step()
            error = nil
            return true
        } catch {
            self.error = error
            AccessibilityNotification.Announcement(error.description).post()
            return false
        }
    }
}

/// The label, typed over in place. Return or a click elsewhere saves it, blank for none; Esc puts the
/// old one back.
private struct WebhookLabelField: View {
    let webhooks: WebhookService
    let id: WebhookEndpoint.ID
    @State private var typed: String
    @FocusState private var focused: Bool

    init(webhooks: WebhookService, id: WebhookEndpoint.ID) {
        (self.webhooks, self.id) = (webhooks, id)
        _typed = State(initialValue: webhooks.label(of: id))
    }

    var body: some View {
        WebhookText(label: "ラベル", prompt: "用途など（任意）", text: $typed)
            .focused($focused)
            .onSubmit { focused = false }
            .onExitCommand {
                typed = webhooks.label(of: id)
                focused = false
            }
            .modifier(WebhookLine(isTyping: focused))
            .onChange(of: focused) { if !focused { commit() } }
            .onDisappear(perform: commit)
    }

    private func commit() {
        webhooks.setLabel(typed, id)
        typed = webhooks.label(of: id)
    }
}

private struct WebhookText: View {
    let label: String
    let prompt: String
    var isSecret = false
    @Binding var text: String

    var body: some View {
        PlaceholderField(label: label, placeholder: prompt, text: $text, isSecret: isSecret)
            .foregroundStyle(Theme.ink)
            .autocorrectionDisabled()
            .accessibilityHint(prompt.replacing("＋ ", with: ""))
    }
}

/// The line that text is typed into: filled while it is, and under the pointer.
private struct WebhookLine: ViewModifier {
    let isTyping: Bool
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, Space.m)
            .frame(minHeight: Size.control)
            .background(RoundedRectangle(cornerRadius: Radius.row, style: .continuous).fill(isTyping ? Theme.fill : hovering ? Theme.hover : .clear))
            .onHover { hovering = $0 }
            .padding(.horizontal, -Space.m)
    }
}
