import SwiftUI

/// The switch of the sync, over the connection it needs.
struct R2SettingsSection: View {
    @ObservedObject var sync: R2SyncService
    @State var isReplacingKey = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            toggleRow
            Group {
                if sync.isConfigured && !isReplacingKey {
                    R2ConnectionStatus(sync: sync) { isReplacingKey = true }
                } else {
                    R2ConnectForm(sync: sync, isReplacing: isReplacingKey) { isReplacingKey = false }
                }
            }
            .padding(Space.l)
            .background(RoundedRectangle(cornerRadius: Radius.row, style: .continuous).fill(Theme.fill))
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
                Text("文字起こし、題名、参加者の名前、フォルダを Cloudflare R2 に置き、同じバケットを使うすべての Mac で見られるようにします。音声は、録音した Mac だけに残ります。会議を削除すると、すべての Mac から消えます。")
                    .type(.caption).foregroundStyle(Theme.faintInk).fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(SwitchStyle())
        .disabled(!sync.isConfigured && !sync.settings.enabled)
    }
}
