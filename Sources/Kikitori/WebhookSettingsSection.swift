import AppKit
import SwiftUI

/// The receivers in the settings. Like the terms, all of it is typed in place, without boxes. A URL
/// and a key show only while they are typed, and only another one can take their place.
struct WebhookSettingsSection: View {
    @ObservedObject var webhooks: WebhookService
    let r2IsOn: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            WebhookNote("会議の出来事を、登録した URL に知らせます。待っているエージェントを起こせます。送るのは会議の ID と出来事の種類だけで、題名や会話は送りません。")
            if !r2IsOn {
                WebhookWarning("Cloudflare R2 への自動アップロードがオフなので、「アップロード完了」「内容の変更」「会議の削除」は届きません。")
            }
            ForEach(webhooks.state.endpoints) { endpoint in
                WebhookRow(webhooks: webhooks, endpoint: endpoint)
                Rectangle().fill(Theme.hairline).frame(height: 1)
            }
            WebhookField(label: "足す送り先の URL", prompt: "送り先の URL を足す") { typed throws(WebhookInputError) in
                try webhooks.add(url: typed)
                AccessibilityNotification.Announcement("送り先を足しました").post()
            }
            WebhookNote("登録したあとに終わった会議から知らせます。届かないときは、約1日、間をあけて送り直します。")
        }
        .onAppear { webhooks.readAddresses() }
    }
}

private struct WebhookRow: View {
    @ObservedObject var webhooks: WebhookService
    let endpoint: WebhookEndpoint
    @State private var isRemoving = false
    @State private var copied = false
    @State private var keyError: WebhookInputError?

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            Toggle(isOn: Binding(get: { endpoint.isOn }, set: { webhooks.setOn($0, endpoint.id) })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).type(.body, strong: true).foregroundStyle(Theme.ink).lineLimit(1).truncationMode(.middle)
                    status
                }
            }
            .toggleStyle(SwitchStyle())
            WebhookField(label: "\(name) の URL", prompt: "別の URL に変える") { typed throws(WebhookInputError) in
                try webhooks.replaceURL(of: endpoint.id, with: typed)
            }
            HStack(alignment: .top, spacing: Space.m) {
                WebhookField(label: "\(name) の署名の鍵", prompt: isSigned ? "署名の鍵 ••••••（変えるときは貼る）" : "署名の鍵を貼る（whsec_…、なくても送れます）", isSecret: true) { typed throws(WebhookInputError) in
                    try webhooks.replaceKey(of: endpoint.id, with: WebhookKey(typed))
                    (copied, keyError) = (false, nil)
                }
                HStack(spacing: Space.m) {
                    if isSigned {
                        Button(copied ? "コピーしました" : "鍵をコピー") { webhooks.key(of: endpoint.id).map(copy) }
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
            }
            if let keyError { WebhookWarning(keyError.description) }
            WebhookNote("知らせる出来事").padding(.top, Space.xs)
            Flow(spacing: Space.xs) {
                ForEach(WebhookEvent.allCases) { event in
                    let isChosen = endpoint.events.contains(event)
                    Button { webhooks.setEvents(endpoint.events.symmetricDifference([event]), endpoint.id) } label: {
                        HStack(spacing: Space.xs) {
                            if isChosen { Image(systemName: "checkmark").type(.caption, strong: true).accessibilityHidden(true) }
                            Text(event.name)
                        }
                    }
                    .buttonStyle(ChipStyle(isChosen: isChosen))
                    .accessibilityLabel("知らせる出来事、\(event.name)")
                    .accessibilityAddTraits(isChosen ? .isSelected : [])
                }
            }
            // The first name, not its chip, lines up with the column.
            .padding(.horizontal, -Space.m)
            HStack(spacing: Space.l) {
                Button(isTesting ? "送っています…" : "テストを送る") { test() }
                    .buttonStyle(SurfaceButtonStyle()).disabled(isTesting)
                    .accessibilityLabel("\(name) にテストを送る")
                Button("送り先を削除…") { isRemoving = true }
                    .buttonStyle(SurfaceButtonStyle(kind: .plain))
                    .accessibilityLabel("\(name) を削除")
            }
            .padding(.vertical, Space.s)
        }
        .confirmationDialog("\(name) を削除します", isPresented: $isRemoving) {
            Button("削除") { webhooks.remove(endpoint.id) }.keyboardShortcut("d", modifiers: .command)
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("URL と署名の鍵を消し、まだ送っていない知らせも送りません。\n元に戻せません。")
        }
    }

    private var name: String { webhooks.maskedURLs[endpoint.id] ?? "送り先" }
    private var isSigned: Bool { webhooks.signed.contains(endpoint.id) }
    private var isTesting: Bool { webhooks.testing.contains(endpoint.id) }

    @ViewBuilder private var status: some View {
        if let trouble = endpoint.trouble {
            WebhookWarning(statusText(trouble))
        } else {
            Text(sentText ?? "まだ送っていません").type(.caption, digits: true).foregroundStyle(Theme.faintInk)
        }
    }

    private var sentText: String? { endpoint.lastSentAt.map { "最後に送れた時刻 \(meetingDate($0))" } }

    private func statusText(_ trouble: WebhookEndpoint.Trouble) -> String {
        let next = trouble.failure == .status(410) ? "オフにしました。"
            : trouble.gaveUp ? "約1日たったので、あきらめた知らせがあります。"
            : webhooks.state.deliveries.contains { $0.id.endpoint == endpoint.id && $0.attempts > 0 } ? "あとで送り直します。" : ""
        return trouble.failure.reason + next
    }

    @discardableResult
    private func setKey(_ key: WebhookKey?) -> Bool {
        copied = false
        do throws(WebhookInputError) {
            try webhooks.replaceKey(of: endpoint.id, with: key)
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

    private func test() {
        Task {
            await webhooks.test(endpoint.id)
            guard let now = webhooks.state.endpoints.first(where: { $0.id == endpoint.id }) else { return }
            AccessibilityNotification.Announcement(now.trouble?.failure.reason ?? "テストが届きました").post()
        }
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
                .accessibilityHint(prompt)
                .padding(.horizontal, Space.m)
                .frame(minHeight: Size.control)
                .background(RoundedRectangle(cornerRadius: Radius.row, style: .continuous).fill(focused ? Theme.fill : hovering ? Theme.hover : .clear))
                .onHover { hovering = $0 }
                .padding(.horizontal, -Space.m)
            if let error { WebhookWarning(error.description) }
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

private struct WebhookNote: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).type(.caption).foregroundStyle(Theme.faintInk).fixedSize(horizontal: false, vertical: true)
    }
}

private struct WebhookWarning: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle")
            .type(.caption).foregroundStyle(Theme.secondaryInk).fixedSize(horizontal: false, vertical: true)
    }
}
