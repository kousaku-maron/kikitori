import SwiftUI

/// Groq or this Mac, with what each means for the recording.
struct EngineChoice: View {
    @Binding var engine: TranscriptionEngine
    var explains = true

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(spacing: Space.s) {
                ForEach(TranscriptionEngine.allCases) { choice in
                    Button { engine = choice } label: { ChoiceLabel(text: choice.title, isChosen: engine == choice) }
                        .buttonStyle(SurfaceButtonStyle(kind: engine == choice ? .strong : .outline, scale: .bar))
                        .accessibilityLabel("文字起こし、\(choice.title)")
                        .accessibilityAddTraits(engine == choice ? .isSelected : [])
                }
            }
            if explains {
                Text(engine.explanation).type(.caption).foregroundStyle(Theme.faintInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

extension TranscriptionEngine {
    var title: String {
        switch self {
        case .groq: "Groq"
        case .haas: "この Mac"
        }
    }

    var explanation: String {
        switch self {
        case .groq: "録った音声を Groq に送って文字にします。API キーが要ります。"
        case .haas: "音声をどこにも送らず、Haas というモデルで、この Mac の中だけで文字にします。API キーは要りません。うまくいかないときも、Groq には送りません。"
        }
    }
}

/// The model that runs on this Mac: how to get it, how far it is, and how to delete it.
struct HaasModelPanel: View {
    @ObservedObject var installer: HaasModelInstaller
    @State private var confirmsRemoval = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Label(status, systemImage: icon)
                .type(.caption, digits: true).foregroundStyle(Theme.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
            if showsProgress {
                ProgressLine(done: installer.receivedBytes, total: installer.totalBytes, label: "ダウンロードの進み",
                             value: "\(installer.receivedBytes * 100 / max(installer.totalBytes, 1)) パーセント")
            }
            HStack(spacing: Space.s) {
                switch installer.state {
                case .absent:
                    Button("ダウンロード", action: installer.start).buttonStyle(SurfaceButtonStyle(kind: .strong, scale: .bar))
                case .downloading:
                    Button("一時停止", action: installer.pause).buttonStyle(SurfaceButtonStyle(kind: .outline, scale: .bar))
                case .paused, .failed:
                    Button("再開", action: installer.start).buttonStyle(SurfaceButtonStyle(kind: .strong, scale: .bar))
                    removeButton
                case .installed: removeButton
                case .checking, .preparing: EmptyView()
                }
            }
        }
        .confirmationDialog("この Mac のモデルを削除しますか？", isPresented: $confirmsRemoval) {
            Button("削除", role: .destructive) { Task { await installer.remove() } }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("また使うには、\(byteLabel(installer.totalBytes)) をダウンロードし直します。会議は消えません。")
        }
    }

    private var removeButton: some View {
        Button("削除") { confirmsRemoval = true }
            .buttonStyle(SurfaceButtonStyle(kind: .outline, scale: .bar))
            .accessibilityLabel("この Mac のモデルを削除")
    }

    private var showsProgress: Bool {
        switch installer.state {
        case .downloading, .paused, .checking: true
        case .failed: installer.receivedBytes > 0 && !installer.folder.isInstalled
        case .absent, .preparing, .installed: false
        }
    }

    private var icon: String {
        switch installer.state {
        case .installed: "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .paused: "pause.circle"
        default: "arrow.down.circle"
        }
    }

    private var status: String {
        let received = "\(byteLabel(installer.receivedBytes)) / \(byteLabel(installer.totalBytes))"
        return switch installer.state {
        case .absent: "モデルが要ります。\(byteLabel(installer.totalBytes)) をダウンロードし、ディスクを約 \(byteLabel(HaasModelInstaller.diskBytes)) 使います。"
        case .downloading: "ダウンロード中… \(received)"
        case .paused: "一時停止中 \(received)"
        case .checking: "届いたファイルを確かめています…"
        case .preparing: "この Mac に合わせて準備しています… 1 分ほどかかることがあります。"
        case .installed: "ダウンロード済み。この Mac だけで文字にできます。"
        case .failed(let message): message
        }
    }
}
