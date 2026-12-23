import SwiftUI

/// The model inside a filled area of 録音の準備: how to get it, how far it is, and how to delete it.
struct HaasModelPanel: View {
    @ObservedObject var installer: HaasModelInstaller
    /// Puts the button to press next in focus.
    let focus: FocusState<SetupStep?>.Binding

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            Label(installer.status, systemImage: icon)
                .type(.caption, digits: true).foregroundStyle(Theme.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
            if installer.showsProgress { HaasProgress(installer: installer, track: Theme.page) }
            HStack(spacing: Space.s) {
                switch installer.state {
                case .absent: startButton("ダウンロード（\(byteLabel(installer.totalBytes))）")
                case .downloading: Button("一時停止", action: installer.pause)
                case .paused, .failed:
                    startButton("再開")
                    HaasRemoveButton(installer: installer, label: "削除")
                case .installed: HaasRemoveButton(installer: installer, label: "削除")
                case .checking, .preparing: EmptyView()
                }
            }
            .buttonStyle(SurfaceButtonStyle(kind: .onFill))
        }
    }

    private func startButton(_ label: String) -> some View {
        Button(label, action: installer.start).buttonStyle(SurfaceButtonStyle(kind: .strong)).focused(focus, equals: .transcription)
    }

    private var icon: String {
        switch installer.state {
        case .installed: "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .paused: "pause.circle"
        case .absent: "circle"
        case .downloading, .checking, .preparing: "arrow.down.circle"
        }
    }
}

struct HaasProgress: View {
    @ObservedObject var installer: HaasModelInstaller
    var track = Theme.fill

    var body: some View {
        ProgressLine(done: installer.receivedBytes, total: installer.totalBytes, label: "ダウンロードの進み",
                     value: "\(installer.receivedBytes * 100 / max(installer.totalBytes, 1)) パーセント", track: track)
    }
}

/// Asks before it deletes.
struct HaasRemoveButton: View {
    let installer: HaasModelInstaller
    let label: String
    @State private var isAsking = false

    var body: some View {
        Button(label) { isAsking = true }
            .accessibilityLabel("モデルを削除")
            .confirmationDialog("モデルを削除しますか？", isPresented: $isAsking) {
                Button("削除", role: .destructive) { Task { await installer.remove() } }
                Button("キャンセル", role: .cancel) {}
            } message: {
                Text("また使うには、\(byteLabel(installer.totalBytes)) をダウンロードし直します。会議は消えません。")
            }
    }
}

extension HaasModelInstaller {
    var showsProgress: Bool {
        switch state {
        case .downloading, .paused, .checking: true
        case .failed: receivedBytes > 0 && !folder.isInstalled
        case .absent, .preparing, .installed: false
        }
    }

    var received: String { "\(byteLabel(receivedBytes)) / \(byteLabel(totalBytes))" }

    var status: String {
        switch state {
        case .absent: "まだありません。ディスクを約 \(byteLabel(Self.diskBytes)) 使います。"
        case .downloading: "ダウンロード中… \(received)"
        case .paused: "一時停止中 \(received)"
        case .checking: "届いたファイルを確かめています…"
        case .preparing: "この Mac に合わせて準備しています… 1 分ほどかかることがあります。"
        case .installed: "ダウンロード済み"
        case .failed(let message): message
        }
    }
}
