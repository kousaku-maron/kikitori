import SwiftUI

/// The switch of the sync, over the connection it needs.
struct R2SettingsSection: View {
    @ObservedObject var sync: R2SyncService
    @State var isReplacingKey = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            // The switch does nothing before the connection, so it comes with it.
            if sync.isConfigured { toggleRow } else { explanation.foregroundStyle(Theme.secondaryInk) }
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

    private var explanation: some View {
        Text("文字起こし、題名、参加者の名前、フォルダを、自分の Cloudflare R2 に置きます。ほかの Mac、CLI、エージェントから使えます。音声は送りません。会議を削除すると、R2 とすべての Mac から消えます。").type(.caption)
            .fixedSize(horizontal: false, vertical: true)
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
                Text("同期する").type(.body).foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                explanation.foregroundStyle(Theme.faintInk)
            }
        }
        .toggleStyle(SwitchStyle())
    }
}
