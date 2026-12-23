import AppKit
import MeetingCore
import SwiftUI

/// The receivers, and the line to add one to.
struct WebhooksPage: View {
    @ObservedObject var webhooks: WebhookService
    let focus: FocusState<SettingsFocus?>.Binding
    let open: (SettingsPage) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            SettingsNote("会議の出来事を、登録した URL に知らせます。送るのは会議の ID と出来事の種類だけで、題名や会話は送りません。")
            ForEach(webhooks.state.endpoints) { endpoint in
                let name = webhooks.name(of: endpoint.id)
                SettingsRows {
                    Toggle(isOn: Binding(get: { endpoint.isOn }, set: { webhooks.setOn($0, endpoint.id) })) {
                        Text(name).type(.body, strong: true).foregroundStyle(Theme.ink).lineLimit(1).truncationMode(.middle)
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
                    SettingsPageRow(page: .webhook(endpoint.id), value: events(endpoint.events), focus: focus, open: open)
                }
            }
            WebhookField(label: "足す送り先の URL", prompt: "＋ 送り先の URL を足す") { typed throws(WebhookInputError) in
                try webhooks.add(url: typed)
                AccessibilityNotification.Announcement("送り先を足しました").post()
            }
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
    let syncIsOn: Bool
    let close: () -> Void
    @State private var isRemoving = false
    @State private var copied = false
    @State private var keyError: WebhookInputError?

    var body: some View {
        let chosen = webhooks.state.endpoints.first { $0.id == id }?.events ?? []
        VStack(alignment: .leading, spacing: Space.xl) {
            section("知らせる出来事") {
                SettingsRows {
                    ForEach(WebhookEvent.allCases) { event in
                        SettingsToggle(title: event.name, note: event.needsSync && !syncIsOn ? "クラウド同期がオンのときに届きます。" : nil,
                                       isOn: Binding(get: { chosen.contains(event) }, set: { _ in webhooks.setEvents(chosen.symmetricDifference([event]), id) }))
                    }
                }
            }
            section("URL") {
                Text(name).type(.body).foregroundStyle(Theme.ink).lineLimit(1).truncationMode(.middle)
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

extension WebhookService {
    func name(of id: WebhookEndpoint.ID) -> String { maskedURLs[id] ?? "送り先" }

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
    @State private var hovering = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            field
                .textFieldStyle(.plain).type(.body).foregroundStyle(Theme.ink)
                .autocorrectionDisabled()
                .focused($focused)
                .onSubmit(commit)
                .onExitCommand { (typed, error) = ("", nil) }
                .background(alignment: .leading) {
                    // The system draws its own placeholder too faint to read.
                    if typed.isEmpty {
                        Text(prompt).type(.body).foregroundStyle(Theme.faintInk).lineLimit(1).accessibilityHidden(true)
                    }
                }
                .accessibilityLabel(label)
                .accessibilityHint(prompt.replacing("＋ ", with: ""))
                .padding(.horizontal, Space.m)
                .frame(minHeight: Size.control)
                .background(RoundedRectangle(cornerRadius: Radius.row, style: .continuous).fill(focused ? Theme.fill : hovering ? Theme.hover : .clear))
                .onHover { hovering = $0 }
                .padding(.horizontal, -Space.m)
            if let error { SettingsWarning(error.description) }
        }
        .onChange(of: focused) { if !focused { commit() } }
        .onChange(of: typed) { if !typed.isEmpty { error = nil } }
    }

    @ViewBuilder private var field: some View {
        if isSecret { SecureField(label, text: $typed, prompt: Text("")) } else { TextField(label, text: $typed, prompt: Text("")) }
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
