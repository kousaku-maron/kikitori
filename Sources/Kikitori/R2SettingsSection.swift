import KikitoriR2
import SwiftUI

/// Settings UI for Cloudflare R2 sync using bucket-scoped R2 API tokens only.
struct R2SettingsSection: View {
    @ObservedObject var sync: R2SyncService
    @State private var endpointInput = ""
    @State private var bucketInput = ""
    @State private var accessKeyIdInput = ""
    @State private var secretKeyInput = ""
    @FocusState private var focusedField: Field?

    private enum Field {
        case endpoint, bucket, accessKeyId, secretKey
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            toggleRow
            card
        }
        .onAppear {
            if !sync.needsReconfiguration {
                endpointInput = sync.settings.displayEndpoint
                bucketInput = sync.settings.bucket
            }
        }
    }

    private var toggleRow: some View {
        Toggle(isOn: Binding(
            get: { sync.settings.enabled && sync.isConfigured },
            set: { newValue in
                sync.settings.enabled = newValue
                if newValue {
                    Task { await sync.flush() }
                }
            }
        )) {
            VStack(alignment: .leading, spacing: 2) {
                Text("会議をほかの Mac と同期").type(.body).foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Text("文字起こし、題名、参加者の名前、フォルダを Cloudflare R2 に置き、同じバケットを使うすべての Mac で見られるようにします。音声は、録音した Mac だけに残ります。会議を削除すると、すべての Mac から消えます。").type(.caption).foregroundStyle(Theme.faintInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(SwitchStyle())
        .disabled(!sync.isConfigured && !sync.settings.enabled)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            if sync.needsReconfiguration {
                Label(
                    "認証方式を特定バケット限定の R2 API トークンに一本化しました。下の欄から S3 Endpoint URL とキーを入力して再設定してください。",
                    systemImage: "exclamationmark.triangle"
                )
                .type(.caption).foregroundStyle(Theme.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
            }

            credentialsForm

            if let statusLine = statusMessage {
                Label(statusLine.text, systemImage: statusLine.icon)
                    .type(.caption).foregroundStyle(Theme.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if sync.isConfigured {
                Rectangle().fill(Theme.hairline).frame(height: 1)
                macRow
                syncRow
            }
        }
        .padding(Space.l)
        .background(RoundedRectangle(cornerRadius: Radius.row, style: .continuous).fill(Theme.fill))
    }

    private var credentialsForm: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text("R2 API トークン（特定バケット限定）").type(.body, strong: true).foregroundStyle(Theme.ink)

            VStack(alignment: .leading, spacing: Space.xs) {
                Text("S3 Endpoint URL").type(.caption).foregroundStyle(Theme.faintInk)
                fieldBox(focused: focusedField == .endpoint) {
                    TextField("S3 Endpoint URL", text: $endpointInput, prompt: Text(""))
                        .textFieldStyle(.plain).type(.body).foregroundStyle(Theme.ink)
                        .focused($focusedField, equals: .endpoint)
                        .claimsSpaceKey(focusedField == .endpoint)
                        .background(alignment: .leading) {
                            if endpointInput.isEmpty {
                                Text("https://<ACCOUNT_ID>.r2.cloudflarestorage.com/<bucket>")
                                    .type(.body).foregroundStyle(Theme.faintInk).accessibilityHidden(true)
                            }
                        }
                        .accessibilityLabel("S3 Endpoint URL")
                }
                .onChange(of: endpointInput) { _, newValue in
                    if let parsed = R2ParsedEndpoint.parse(newValue), let extractedBucket = parsed.bucket {
                        bucketInput = extractedBucket
                    }
                }
                if let parsed = parsedEndpoint {
                    Text(extractedSummary(for: parsed))
                        .type(.caption, digits: true).foregroundStyle(Theme.secondaryInk)
                }
            }

            if showsBucketField {
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text("バケット名").type(.caption).foregroundStyle(Theme.faintInk)
                    fieldBox(focused: focusedField == .bucket) {
                        TextField("バケット名", text: $bucketInput, prompt: Text(""))
                            .textFieldStyle(.plain).type(.body).foregroundStyle(Theme.ink)
                            .focused($focusedField, equals: .bucket)
                            .claimsSpaceKey(focusedField == .bucket)
                            .background(alignment: .leading) {
                                if bucketInput.isEmpty {
                                    Text("例: kikitori-meetings")
                                        .type(.body).foregroundStyle(Theme.faintInk).accessibilityHidden(true)
                                }
                            }
                            .accessibilityLabel("バケット名")
                    }
                }
            }

            VStack(alignment: .leading, spacing: Space.xs) {
                Text("Access Key ID").type(.caption).foregroundStyle(Theme.faintInk)
                fieldBox(focused: focusedField == .accessKeyId) {
                    TextField("Access Key ID", text: $accessKeyIdInput, prompt: Text(""))
                        .textFieldStyle(.plain).type(.body).foregroundStyle(Theme.ink)
                        .focused($focusedField, equals: .accessKeyId)
                        .claimsSpaceKey(focusedField == .accessKeyId)
                        .background(alignment: .leading) {
                            if accessKeyIdInput.isEmpty {
                                Text(canReuseStoredKeys ? "保存済み（上書き時のみ入力）" : "Access Key ID")
                                    .type(.body).foregroundStyle(Theme.faintInk).accessibilityHidden(true)
                            }
                        }
                        .accessibilityLabel("Access Key ID")
                }
            }

            VStack(alignment: .leading, spacing: Space.xs) {
                Text("Secret Access Key").type(.caption).foregroundStyle(Theme.faintInk)
                fieldBox(focused: focusedField == .secretKey) {
                    SecureField("Secret Access Key", text: $secretKeyInput, prompt: Text(""))
                        .textFieldStyle(.plain).type(.body).foregroundStyle(Theme.ink)
                        .focused($focusedField, equals: .secretKey)
                        .onSubmit { verifyAndSave() }
                        .claimsSpaceKey(focusedField == .secretKey)
                        .background(alignment: .leading) {
                            if secretKeyInput.isEmpty {
                                Text(canReuseStoredKeys ? "保存済み（上書き時のみ入力）" : "Secret Access Key")
                                    .type(.body).foregroundStyle(Theme.faintInk).accessibilityHidden(true)
                            }
                        }
                        .accessibilityLabel("Secret Access Key")
                }
            }

            HStack(spacing: Space.s) {
                Button(isChecking ? "検証中…" : "接続を検証して保存", action: verifyAndSave)
                    .buttonStyle(SurfaceButtonStyle(kind: canSubmit ? .strong : .onFill))
                    .disabled(isChecking || !canSubmit)
                if sync.hasStoredKeys || sync.needsReconfiguration {
                    Button("削除") {
                        sync.deleteCredentials()
                        endpointInput = ""
                        bucketInput = ""
                        accessKeyIdInput = ""
                        secretKeyInput = ""
                    }
                    .buttonStyle(SurfaceButtonStyle(kind: .onFill))
                    .accessibilityLabel("Cloudflare R2 の認証情報を削除")
                } else {
                    Link("R2 トークンの作成手順", destination: URL(string: "https://developers.cloudflare.com/r2/api/tokens/")!)
                        .buttonStyle(SurfaceButtonStyle(kind: .plain))
                }
                Spacer(minLength: Space.s)
                connectionBadge
            }

            Text("Cloudflare の『Manage R2 API Tokens』で対象バケット限定（Object Read & Write / Apply to specific buckets only）のトークンを作成し、バケット付き S3 Endpoint URL とキーを貼り付けてください。")
                .type(.caption).foregroundStyle(Theme.faintInk).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var macRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
            VStack(alignment: .leading, spacing: 2) {
                Text("この Mac の名前").type(.body).foregroundStyle(Theme.ink)
                Text("ほかの Mac で、録音した Mac として出ます。").type(.caption).foregroundStyle(Theme.faintInk)
            }
            Spacer(minLength: Space.s)
            InlineTitle(sync.macName, role: .body, strong: false, subject: "この Mac の名前") { sync.renameMac($0) }
                .multilineTextAlignment(.trailing)
        }
    }

    private var syncRow: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(spacing: Space.s) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(syncStatusSummary).type(.caption, digits: true).foregroundStyle(Theme.secondaryInk)
                    if let error = sync.lastError {
                        Text(error).type(.caption).foregroundStyle(Theme.secondaryInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: Space.s)
                Button(sync.isSyncing ? "同期中…" : "今すぐ同期") {
                    sync.checkEverything()
                }
                .buttonStyle(SurfaceButtonStyle(kind: .onFill))
                .disabled(sync.isSyncing || !sync.isConfigured || !sync.settings.enabled)
            }
        }
    }

    private var connectionBadge: some View {
        let (label, icon): (String, String) = switch sync.connectionState {
        case .checking: ("検証中…", "arrow.triangle.2.circlepath")
        case .connected: ("接続済み", "checkmark.circle.fill")
        case .failed: ("接続できません", "exclamationmark.triangle")
        case .idle:
            if sync.needsReconfiguration {
                ("再設定が必要", "exclamationmark.triangle")
            } else if sync.isConfigured {
                ("設定済み", "checkmark.circle.fill")
            } else {
                ("未設定", "circle")
            }
        }
        return Label(label, systemImage: icon).type(.caption).foregroundStyle(Theme.secondaryInk)
    }

    private var statusMessage: (icon: String, text: String)? {
        switch sync.connectionState {
        case .failed(let message):
            return ("exclamationmark.triangle", message)
        case .idle, .checking, .connected:
            return nil
        }
    }

    private var syncStatusSummary: String {
        if sync.isSyncing { return "同期しています…" }
        if sync.pendingCount > 0 { return "未同期: \(sync.pendingCount) 件（次回オンライン時に再送します）" }
        if let lastSyncedAt = sync.lastSyncedAt {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "ja_JP")
            formatter.dateStyle = .short
            formatter.timeStyle = .short
            return "最終同期: \(formatter.string(from: lastSyncedAt))"
        }
        return sync.settings.enabled ? "まだ同期していません" : "同期はオフです"
    }

    private var isChecking: Bool {
        if case .checking = sync.connectionState { return true }
        return false
    }

    private var parsedEndpoint: R2ParsedEndpoint? {
        R2ParsedEndpoint.parse(endpointInput)
    }

    private var showsBucketField: Bool {
        parsedEndpoint?.bucket == nil
    }

    private var canReuseStoredKeys: Bool {
        sync.hasStoredKeys && !sync.needsReconfiguration
    }

    private var canSubmit: Bool {
        let trimmedEndpoint = endpointInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedEndpoint.isEmpty else { return false }
        let hasBucket = !(parsedEndpoint?.bucket ?? "").isEmpty || !bucketInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard hasBucket else { return false }
        let hasKeys = (!accessKeyIdInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !secretKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) || canReuseStoredKeys
        return hasKeys
    }

    private func extractedSummary(for parsed: R2ParsedEndpoint) -> String {
        var parts: [String] = []
        if !parsed.accountId.isEmpty { parts.append("Account ID: \(parsed.accountId)") }
        if let bucket = parsed.bucket { parts.append("バケット: \(bucket)") }
        if parsed.jurisdiction != .default { parts.append("リージョン: \(parsed.jurisdiction.displayName)") }
        return parts.joined(separator: " / ")
    }

    private func verifyAndSave() {
        Task {
            await sync.verifyAndSave(
                endpoint: endpointInput,
                bucket: bucketInput,
                accessKeyId: accessKeyIdInput.isEmpty ? nil : accessKeyIdInput,
                secretAccessKey: secretKeyInput.isEmpty ? nil : secretKeyInput
            )
            if case .connected = sync.connectionState {
                endpointInput = sync.settings.displayEndpoint
                bucketInput = sync.settings.bucket
                accessKeyIdInput = ""
                secretKeyInput = ""
            }
        }
    }

    private func fieldBox<Content: View>(focused: Bool, @ViewBuilder content: () -> Content) -> some View {
        content()
            .frame(minHeight: Size.control)
            .padding(.horizontal, Space.m)
            .background(RoundedRectangle(cornerRadius: Radius.field, style: .continuous).fill(Theme.page))
            .overlay(RoundedRectangle(cornerRadius: Radius.field, style: .continuous)
                .strokeBorder(focused ? Theme.accent : Theme.faintInk, lineWidth: focused ? 1.5 : 1))
    }
}
