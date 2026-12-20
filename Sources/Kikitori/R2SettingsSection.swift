import KikitoriR2
import SwiftUI

/// Settings UI for Cloudflare R2 one-way sync, styled in the same "paper" design as `ModelPicker`.
struct R2SettingsSection: View {
    @ObservedObject var sync: R2SyncService
    @State private var tokenInput = ""
    @State private var accountIdInput = ""
    @State private var bucketInput = ""
    @State private var newBucketName = "kikitori-meetings"
    @State private var showNewBucket = false
    @State private var showAdvanced = false
    @State private var manualAccessKeyId = ""
    @State private var manualSecretKey = ""
    @State private var manualEndpoint = ""
    @State private var manualJurisdiction: R2Jurisdiction = .default
    @FocusState private var tokenFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            toggleRow
            card
        }
        .onAppear {
            accountIdInput = sync.settings.accountId
            bucketInput = sync.settings.bucket
            manualEndpoint = sync.settings.customEndpoint
            manualJurisdiction = sync.settings.jurisdiction
            showAdvanced = sync.settings.useManualS3
        }
    }

    private var toggleRow: some View {
        Toggle(isOn: Binding(
            get: { sync.settings.enabled },
            set: { newValue in
                sync.settings.enabled = newValue
                if newValue {
                    Task { await sync.flush() }
                }
            }
        )) {
            VStack(alignment: .leading, spacing: 2) {
                Text("会議ログを Cloudflare R2 に自動アップロード").type(.body).foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Text("JSON と Markdown だけを上げます。音声ファイルは上げません。").type(.caption).foregroundStyle(Theme.faintInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(SwitchStyle())
        .disabled(!sync.isConfigured && !sync.settings.enabled)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            tokenEntry
            if case .needsAccountId(let message) = sync.connectionState {
                accountIdPrompt(message: message)
            }
            if !sync.availableAccounts.isEmpty && sync.availableAccounts.count > 1 {
                accountPicker
            }
            if hasResolvedConnection {
                resolvedDetails
            }
            if let statusLine = statusMessage {
                statusRow(statusLine)
            }
            if sync.isConfigured {
                syncRow
            }
            advancedSection
        }
        .padding(Space.l)
        .background(RoundedRectangle(cornerRadius: Radius.row, style: .continuous).fill(Theme.fill))
    }

    private var tokenEntry: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text("Cloudflare API トークン").type(.body, strong: true).foregroundStyle(Theme.ink)
            fieldBox(focused: tokenFocused) {
                SecureField("Cloudflare API トークン", text: $tokenInput, prompt: Text(""))
                    .textFieldStyle(.plain).type(.body).foregroundStyle(Theme.ink)
                    .focused($tokenFocused)
                    .onSubmit { verifyToken() }
                    .claimsSpaceKey(tokenFocused)
                    .background(alignment: .leading) {
                        if tokenInput.isEmpty {
                            Text(sync.hasStoredToken ? "新しいトークンで上書き" : "API トークンを貼り付け")
                                .type(.body).foregroundStyle(Theme.faintInk).accessibilityHidden(true)
                        }
                    }
                    .accessibilityLabel("Cloudflare API トークン")
            }
            HStack(spacing: Space.s) {
                Button(isChecking ? "検証中…" : "接続を検証して保存", action: verifyToken)
                    .buttonStyle(SurfaceButtonStyle(kind: trimmedToken.isEmpty ? .onFill : .strong))
                    .disabled(isChecking || (trimmedToken.isEmpty && !sync.hasStoredToken))
                if sync.hasStoredToken || sync.hasStoredManualKeys {
                    Button("削除") {
                        sync.deleteCredentials()
                        tokenInput = ""
                        accountIdInput = ""
                        bucketInput = ""
                        manualAccessKeyId = ""
                        manualSecretKey = ""
                    }
                    .buttonStyle(SurfaceButtonStyle(kind: .onFill))
                    .accessibilityLabel("Cloudflare R2 の認証情報を削除")
                } else {
                    Link("トークンを作る", destination: URL(string: "https://dash.cloudflare.com/profile/api-tokens")!)
                        .buttonStyle(SurfaceButtonStyle(kind: .plain))
                }
                Spacer(minLength: Space.s)
                connectionBadge
            }
            Text("Workers R2 Storage: Edit（一覧も使うなら Account Settings: Read）を付けた User API トークン1本で、Account ID・S3 鍵・バケットを自動で取得します。")
                .type(.caption).foregroundStyle(Theme.faintInk).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func accountIdPrompt(message: String) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text(message).type(.caption).foregroundStyle(Theme.secondaryInk).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Space.s) {
                TextField("Account ID", text: $accountIdInput, prompt: Text("32文字の Account ID"))
                    .textFieldStyle(.plain).type(.body).foregroundStyle(Theme.ink)
                    .padding(.horizontal, Space.m).frame(minHeight: Size.control)
                    .background(RoundedRectangle(cornerRadius: Radius.field, style: .continuous).fill(Theme.page))
                    .overlay(RoundedRectangle(cornerRadius: Radius.field, style: .continuous).strokeBorder(Theme.faintInk, lineWidth: 1))
                Button("再検証", action: verifyToken)
                    .buttonStyle(SurfaceButtonStyle(kind: .onFill))
                    .disabled(isChecking || accountIdInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private var accountPicker: some View {
        HStack(spacing: Space.s) {
            Text("アカウント").type(.body).foregroundStyle(Theme.ink)
            Spacer()
            Picker("アカウント", selection: Binding(
                get: { sync.settings.accountId },
                set: { id in Task { await sync.selectAccount(id) } }
            )) {
                ForEach(sync.availableAccounts) { account in
                    Text(account.name).tag(account.id)
                }
            }
            .labelsHidden()
        }
    }

    private var resolvedDetails: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Rectangle().fill(Theme.hairline).frame(height: 1)
            HStack {
                Text("接続先").type(.caption).foregroundStyle(Theme.faintInk)
                Spacer()
                Text(connectionTargetText).type(.caption, digits: true).foregroundStyle(Theme.secondaryInk)
            }
            if !sync.availableBuckets.isEmpty {
                HStack(spacing: Space.s) {
                    Text("バケット").type(.body).foregroundStyle(Theme.ink)
                    Spacer()
                    Picker("バケット", selection: Binding(
                        get: { sync.settings.bucket },
                        set: { name in Task { await sync.selectBucket(name) } }
                    )) {
                        ForEach(sync.availableBuckets) { bucket in
                            Text(bucket.name).tag(bucket.name)
                        }
                    }
                    .labelsHidden()
                    if !showNewBucket {
                        Button("新規作成") { showNewBucket = true }
                            .buttonStyle(SurfaceButtonStyle(kind: .plain))
                    }
                }
            } else if sync.hasStoredToken {
                HStack(spacing: Space.s) {
                    TextField("バケット名", text: $bucketInput, prompt: Text("例: kikitori-meetings"))
                        .textFieldStyle(.plain).type(.body).foregroundStyle(Theme.ink)
                        .padding(.horizontal, Space.m).frame(minHeight: Size.control)
                        .background(RoundedRectangle(cornerRadius: Radius.field, style: .continuous).fill(Theme.page))
                        .overlay(RoundedRectangle(cornerRadius: Radius.field, style: .continuous).strokeBorder(Theme.faintInk, lineWidth: 1))
                    Button("使う") {
                        Task { await sync.selectBucket(bucketInput.trimmingCharacters(in: .whitespacesAndNewlines)) }
                    }
                    .buttonStyle(SurfaceButtonStyle(kind: .onFill))
                    .disabled(bucketInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isChecking)
                }
            }
            if showNewBucket || (sync.availableBuckets.isEmpty && sync.hasStoredToken && sync.settings.bucket.isEmpty) {
                HStack(spacing: Space.s) {
                    TextField("新しいバケット名", text: $newBucketName, prompt: Text("kikitori-meetings"))
                        .textFieldStyle(.plain).type(.body).foregroundStyle(Theme.ink)
                        .padding(.horizontal, Space.m).frame(minHeight: Size.control)
                        .background(RoundedRectangle(cornerRadius: Radius.field, style: .continuous).fill(Theme.page))
                        .overlay(RoundedRectangle(cornerRadius: Radius.field, style: .continuous).strokeBorder(Theme.faintInk, lineWidth: 1))
                    Button(sync.isCreatingBucket ? "作成中…" : "作成") {
                        Task {
                            await sync.createBucket(named: newBucketName)
                            if sync.bucketCreateError == nil { showNewBucket = false }
                        }
                    }
                    .buttonStyle(SurfaceButtonStyle(kind: .onFill))
                    .disabled(sync.isCreatingBucket || newBucketName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if let error = sync.bucketCreateError {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .type(.caption).foregroundStyle(Theme.secondaryInk).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var syncRow: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Rectangle().fill(Theme.hairline).frame(height: 1)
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
                    sync.enqueueAllMeetings()
                }
                .buttonStyle(SurfaceButtonStyle(kind: .onFill))
                .disabled(sync.isSyncing || !sync.isConfigured || !sync.settings.enabled)
            }
        }
    }

    private var advancedSection: some View {
        DisclosureGroup("詳細設定（S3 鍵・Account ID・エンドポイントを手で指定）", isExpanded: $showAdvanced) {
            VStack(alignment: .leading, spacing: Space.s) {
                Text("Account ID と R2 の S3 互換キーを直接入れる場合に使います。").type(.caption).foregroundStyle(Theme.faintInk)
                plainField("Account ID", text: $accountIdInput, placeholder: "32文字の Account ID")
                plainField("バケット名", text: $bucketInput, placeholder: "例: kikitori-meetings")
                HStack(spacing: Space.xs) {
                    Text("リージョン").type(.caption).foregroundStyle(Theme.faintInk)
                    Spacer()
                    ForEach(R2Jurisdiction.allCases) { jurisdiction in
                        Button(jurisdiction.displayName) { manualJurisdiction = jurisdiction }
                            .buttonStyle(ChipStyle(isChosen: manualJurisdiction == jurisdiction))
                    }
                }
                plainField("エンドポイント（任意）", text: $manualEndpoint, placeholder: "https://<ACCOUNT_ID>.r2.cloudflarestorage.com")
                plainField("Access Key ID", text: $manualAccessKeyId, placeholder: sync.hasStoredManualKeys ? "保存済み（上書き時のみ入力）" : "Access Key ID")
                fieldBox(focused: false) {
                    SecureField("Secret Access Key", text: $manualSecretKey, prompt: Text(""))
                        .textFieldStyle(.plain).type(.body).foregroundStyle(Theme.ink)
                        .background(alignment: .leading) {
                            if manualSecretKey.isEmpty {
                                Text(sync.hasStoredManualKeys ? "保存済み（上書き時のみ入力）" : "Secret Access Key")
                                    .type(.body).foregroundStyle(Theme.faintInk).accessibilityHidden(true)
                            }
                        }
                }
                Button(isChecking ? "検証中…" : "S3 鍵で検証して保存") {
                    Task {
                        await sync.verifyAndSaveManualS3(
                            accountId: accountIdInput,
                            bucket: bucketInput,
                            accessKeyId: manualAccessKeyId.isEmpty ? nil : manualAccessKeyId,
                            secretAccessKey: manualSecretKey.isEmpty ? nil : manualSecretKey,
                            jurisdiction: manualJurisdiction,
                            customEndpoint: manualEndpoint
                        )
                        if case .connected = sync.connectionState {
                            manualAccessKeyId = ""
                            manualSecretKey = ""
                        }
                    }
                }
                .buttonStyle(SurfaceButtonStyle(kind: .onFill))
                .disabled(isChecking)
            }
            .padding(.top, Space.s)
        }
        .type(.caption).foregroundStyle(Theme.secondaryInk)
    }

    private func statusRow(_ message: (icon: String, text: String)) -> some View {
        Label(message.text, systemImage: message.icon)
            .type(.caption).foregroundStyle(Theme.secondaryInk)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var connectionBadge: some View {
        let (label, icon): (String, String) = switch sync.connectionState {
        case .checking: ("検証中…", "arrow.triangle.2.circlepath")
        case .connected(let result):
            (result.s3Verified ? "接続済み" : "認証済み", "checkmark.circle.fill")
        case .needsAccountId: ("Account ID が必要", "exclamationmark.triangle")
        case .failed: ("接続できません", "exclamationmark.triangle")
        case .idle:
            (sync.isConfigured ? "設定済み" : "未設定", sync.isConfigured ? "checkmark.circle.fill" : "circle")
        }
        return Label(label, systemImage: icon).type(.caption).foregroundStyle(Theme.secondaryInk)
    }

    private var statusMessage: (icon: String, text: String)? {
        switch sync.connectionState {
        case .connected(let result):
            if let warning = result.warning {
                return ("info.circle", warning)
            }
            if !result.s3Verified {
                return ("info.circle", "トークンを確認しました。バケットを選ぶか作成するとアップロードできます。")
            }
            return nil
        case .failed(let message):
            return ("exclamationmark.triangle", message)
        case .idle, .checking, .needsAccountId:
            return nil
        }
    }

    private var hasResolvedConnection: Bool {
        if !sync.settings.accountId.isEmpty { return true }
        if case .connected = sync.connectionState { return true }
        return false
    }

    private var connectionTargetText: String {
        let account = sync.settings.accountName.isEmpty ? sync.settings.accountId : sync.settings.accountName
        let kind = sync.settings.tokenKind.displayName
        return "\(account) / \(kind)"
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
        return sync.settings.enabled ? "まだ同期していません" : "自動アップロードはオフです"
    }

    private var trimmedToken: String { tokenInput.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var isChecking: Bool {
        if case .checking = sync.connectionState { return true }
        return false
    }

    private func verifyToken() {
        Task {
            await sync.verifyAndSaveToken(
                trimmedToken.isEmpty ? nil : trimmedToken,
                preferredAccountId: accountIdInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : accountIdInput,
                preferredBucket: bucketInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : bucketInput
            )
            if case .connected = sync.connectionState {
                tokenInput = ""
                accountIdInput = sync.settings.accountId
                bucketInput = sync.settings.bucket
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

    private func plainField(_ label: String, text: Binding<String>, placeholder: String) -> some View {
        fieldBox(focused: false) {
            TextField(label, text: text, prompt: Text(""))
                .textFieldStyle(.plain).type(.body).foregroundStyle(Theme.ink)
                .background(alignment: .leading) {
                    if text.wrappedValue.isEmpty {
                        Text(placeholder).type(.body).foregroundStyle(Theme.faintInk).accessibilityHidden(true)
                    }
                }
        }
    }
}
