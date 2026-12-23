import KikitoriR2
import MeetingCore
import SwiftUI

// The two halves of the connection to the bucket: `R2ConnectForm` until there is one and to change its
// key, `R2ConnectionStatus` after that. Neither knows where it is shown.

/// How to get a key, and where to paste it.
struct R2ConnectForm: View {
    @ObservedObject var sync: R2SyncService
    /// Whether this is about another key for the bucket that is connected.
    let isReplacing: Bool
    /// After the new key was saved, or the user kept the old one.
    let onEnd: () -> Void
    @State private var draft: R2KeyDraft
    /// Whether the user asked for the check, so that a field still being typed in may be found wrong.
    @State private var wasSubmitted = false
    @FocusState private var focusedField: R2KeyDraft.Field?
    @Environment(\.openURL) private var openURL

    /// The page that https://developers.cloudflare.com/r2/api/tokens/ starts from.
    static let cloudflarePage = URL(string: "https://dash.cloudflare.com/?to=/:account/r2/overview")!

    init(sync: R2SyncService, isReplacing: Bool = false, draft: R2KeyDraft? = nil, onEnd: @escaping () -> Void = {}) {
        self.sync = sync
        self.isReplacing = isReplacing
        self.onEnd = onEnd
        let connected = R2KeyDraft(endpoint: "\(sync.settings.displayEndpoint)/\(sync.settings.bucket)")
        _draft = State(initialValue: draft ?? (isReplacing ? connected : R2KeyDraft()))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            Text(isReplacing ? "鍵を替える" : "Cloudflare R2 につなぐ").type(.body, strong: true).foregroundStyle(Theme.ink)
            if sync.needsReconfiguration {
                warning("前の版の鍵は使えなくなりました。下の手順で、新しい鍵を作ってください。")
            }
            VStack(alignment: .leading, spacing: Space.m) {
                step(1, "Cloudflare の R2 で、API Tokens の Manage を開く", isReplacing ? nil : "バケットがなければ、先に Create bucket で作ります。") {
                    Button("Cloudflare を開く") { openURL(Self.cloudflarePage) }
                        .buttonStyle(SurfaceButtonStyle(kind: .onFill)).padding(.top, Space.xs)
                }
                step(2, "Create User API token で、鍵を作る", "Permissions は Object Read & Write。バケットは Apply to specific buckets only で、使う1つだけを選びます。CLI 用の Object Read only の鍵は使えません。")
                step(3, "出てきた Access Key ID と Secret Access Key を貼る", "Token value は使いません。Secret Access Key は1回しか出ません。")
            }
            VStack(alignment: .leading, spacing: Space.m) {
                field(.accessKeyId, "Access Key ID", prompt: storedPrompt)
                field(.secretKey, "Secret Access Key", prompt: storedPrompt)
                field(.endpoint, "S3 Endpoint URL", prompt: R2KeyDraft.endpointExample, hint: endpointHint)
                if draft.needsBucket { field(.bucket, "バケット名", hint: "鍵を作るときに選んだバケットです。") }
            }
            HStack(spacing: Space.l) {
                Button(isChecking ? "検証中…" : "接続を検証して保存", action: submit)
                    .buttonStyle(SurfaceButtonStyle(kind: canPress ? .strong : .onFill))
                    .disabled(isChecking || !canPress)
                if isReplacing {
                    Button("やめる", action: cancel).disabled(isChecking)
                } else if sync.hasStoredKeys || sync.needsReconfiguration {
                    R2DisconnectButton(sync: sync)
                }
            }
            .buttonStyle(SurfaceButtonStyle(kind: .plain))
            if case .failed(let message) = sync.connectionState { warning(message) }
        }
        .onExitCommand { if isReplacing, !isChecking { cancel() } }
        .takesKeyboard(if: isReplacing) { focusedField = .accessKeyId }
        .onChange(of: draft) { wasSubmitted = false }
    }

    private func step(_ number: Int, _ title: String, _ detail: String?, @ViewBuilder action: () -> some View = { EmptyView() }) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
            Text("\(number)").type(.body, digits: true).foregroundStyle(Theme.faintInk)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).type(.body).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
                if let detail { note(detail) }
                action()
            }
        }
    }

    private func field(_ field: R2KeyDraft.Field, _ label: String, prompt: String = "", hint: String? = nil) -> some View {
        let isFocused = focusedField == field
        let text = $draft[field]
        // The keys stay hidden, also one in the wrong field.
        let isSecret = field == .accessKeyId || field == .secretKey
        let mistake = shownMistake(in: field)
        return VStack(alignment: .leading, spacing: Space.xs) {
            note(label).accessibilityHidden(true)
            Group {
                if isSecret { SecureField(label, text: text, prompt: Text("")) } else { TextField(label, text: text, prompt: Text("")) }
            }
            .textFieldStyle(.plain).type(.body).foregroundStyle(Theme.ink)
            .autocorrectionDisabled()
            .focused($focusedField, equals: field)
            .onSubmit(submit)
            .claimsSpaceKey(isFocused)
            .background(alignment: .leading) {
                // The system draws its own placeholder too faint to read.
                if draft[field].isEmpty {
                    Text(prompt).type(.body).foregroundStyle(Theme.faintInk).lineLimit(1).minimumScaleFactor(0.7).accessibilityHidden(true)
                }
            }
            .accessibilityLabel(label)
            .accessibilityHint(mistake ?? hint ?? prompt)
            .frame(minHeight: Size.control)
            .padding(.horizontal, Space.m)
            .background(RoundedRectangle(cornerRadius: Radius.field, style: .continuous).fill(Theme.page))
            .overlay(RoundedRectangle(cornerRadius: Radius.field, style: .continuous)
                .strokeBorder(isFocused ? Theme.accent : Theme.faintInk, lineWidth: isFocused ? 1.5 : 1))
            if let mistake { warning(mistake) } else if let hint { note(hint) }
        }
    }

    /// A URL is wrong until it is typed to its end.
    private func shownMistake(in field: R2KeyDraft.Field) -> String? {
        if field == .endpoint, focusedField == field, !wasSubmitted { return nil }
        return draft.mistake(in: field)?.text(in: field)
    }

    private var endpointHint: String {
        draft.parsed?.bucket.map { "バケット：\($0)" } ?? "鍵ができた画面の、いちばん下に出ます。"
    }

    private var storedPrompt: String { canReuseStoredKey ? "保存済み（替えるときだけ貼る）" : "" }
    private var canReuseStoredKey: Bool { sync.hasStoredKeys && !sync.needsReconfiguration }

    /// Whether a press leads on: to the check, or to what is wrong.
    private var canPress: Bool {
        guard let field = draft.firstToCorrect(hasStoredKey: canReuseStoredKey) else { return true }
        return !draft[field].isEmpty
    }

    private var isChecking: Bool { sync.connectionState == .checking }

    /// Goes to the first field that is empty or wrong, or has the key checked and saved.
    private func submit() {
        guard !isChecking else { return }
        if let field = draft.firstToCorrect(hasStoredKey: canReuseStoredKey) {
            focusedField = field
            if let mistake = draft.mistake(in: field) {
                wasSubmitted = true
                announce(mistake.text(in: field))
            }
            return
        }
        let typed = draft
        Task {
            await sync.verifyAndSave(endpoint: typed.endpoint, bucket: typed.needsBucket ? typed.bucket : "",
                                     accessKeyId: typed.accessKeyId.isEmpty ? nil : typed.accessKeyId,
                                     secretAccessKey: typed.secretKey.isEmpty ? nil : typed.secretKey)
            switch sync.connectionState {
            case .connected:
                announce("つながりました")
                onEnd()
            case .failed(let message): announce(message)
            case .idle, .checking: break
            }
        }
    }

    private func cancel() {
        sync.forgetFailedCheck()
        onEnd()
    }
}

/// The bucket that is connected, and how the sync goes.
struct R2ConnectionStatus: View {
    @ObservedObject var sync: R2SyncService
    let onReplaceKey: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                Text(sync.settings.bucket).type(.body, strong: true).foregroundStyle(Theme.ink)
                    .lineLimit(1).truncationMode(.middle)
                    .accessibilityLabel("バケット、\(sync.settings.bucket)")
                Spacer(minLength: Space.s)
                Label(sync.lastError == nil ? "接続済み" : "同期できていません", systemImage: sync.lastError == nil ? "checkmark.circle.fill" : "exclamationmark.triangle")
                    .type(.caption).foregroundStyle(Theme.secondaryInk).fixedSize()
            }
            if let error = sync.lastError {
                VStack(alignment: .leading, spacing: Space.s) {
                    warning(error)
                    if sync.needsAnotherKey { Button("鍵を替える", action: onReplaceKey).buttonStyle(SurfaceButtonStyle(kind: .strong)) }
                }
            }
            HStack(spacing: Space.s) {
                Text(syncStatus).type(.caption, digits: true).foregroundStyle(Theme.secondaryInk).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: Space.s)
                Button(sync.isSyncing ? "同期中…" : "今すぐ同期") { sync.checkEverything() }
                    .buttonStyle(SurfaceButtonStyle(kind: .onFill))
                    .disabled(sync.isSyncing || !sync.settings.enabled)
            }
            Rectangle().fill(Theme.hairline).frame(height: 1)
            macRow
            Rectangle().fill(Theme.hairline).frame(height: 1)
            HStack(spacing: Space.l) {
                if !sync.needsAnotherKey { Button("鍵を替える", action: onReplaceKey) }
                R2DisconnectButton(sync: sync)
            }
            .buttonStyle(SurfaceButtonStyle(kind: .plain))
        }
    }

    private var macRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
            VStack(alignment: .leading, spacing: 2) {
                Text("この Mac の名前").type(.body).foregroundStyle(Theme.ink)
                note("ほかの Mac で、録音した Mac として出ます。")
            }
            Spacer(minLength: Space.s)
            InlineTitle(sync.macName, role: .body, strong: false, subject: "この Mac の名前") { sync.renameMac($0) }
                .multilineTextAlignment(.trailing)
        }
    }

    private var syncStatus: String {
        if !sync.settings.enabled { return "同期はオフです。「同期する」を入れると始まります。" }
        if sync.isSyncing { return "同期しています…" }
        if sync.pendingCount > 0 { return "未同期: \(sync.pendingCount) 件" + (sync.lastError == nil ? "（次回オンライン時に再送します）" : "") }
        guard let lastSyncedAt = sync.lastSyncedAt else { return "まだ同期していません" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return "最終同期: \(formatter.string(from: lastSyncedAt))"
    }
}

/// Asks first, and says what stays.
private struct R2DisconnectButton: View {
    let sync: R2SyncService
    @State private var isAsking = false

    var body: some View {
        Button("接続を外す…") { isAsking = true }
            .confirmationDialog("R2 との接続を外しますか？", isPresented: $isAsking) {
                Button("接続を外す") { sync.deleteCredentials() }.keyboardShortcut("d", modifiers: .command)
                Button("キャンセル", role: .cancel) {}
            } message: {
                Text("この Mac に保存した鍵とつなぎ先を消し、同期を止めます。\nR2 にある会議も、この Mac にある会議も消えません。")
            }
    }
}

@MainActor private func note(_ text: String) -> some View {
    Text(text).type(.caption).foregroundStyle(Theme.faintInk).fixedSize(horizontal: false, vertical: true)
}

@MainActor private func warning(_ text: String) -> some View {
    Label(text, systemImage: "exclamationmark.triangle")
        .type(.caption).foregroundStyle(Theme.secondaryInk).fixedSize(horizontal: false, vertical: true)
}

@MainActor private func announce(_ text: String) { AccessibilityNotification.Announcement(text).post() }
