import SwiftUI

/// The model: how to get it, how far it is, and how to delete it.
struct HaasModelPanel: View {
    @ObservedObject var installer: HaasModelInstaller
    /// With a title the panel is a row of the settings, with its buttons at the end. Without one it is
    /// inside a filled area, with its buttons below.
    var title: String?
    /// Puts the button to press next in focus.
    var focus: FocusState<SetupStep?>.Binding?
    @State private var confirmsRemoval = false

    var body: some View {
        VStack(alignment: .leading, spacing: title == nil ? Space.m : Space.s) {
            HStack(spacing: Space.l) {
                VStack(alignment: .leading, spacing: 2) {
                    if let title { Text(title).type(.body).foregroundStyle(Theme.ink) }
                    Label(status, systemImage: icon)
                        .type(.caption, digits: true).foregroundStyle(Theme.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                if title != nil {
                    Spacer(minLength: 0)
                    buttons
                }
            }
            if showsProgress {
                ProgressLine(done: installer.receivedBytes, total: installer.totalBytes, label: "ダウンロードの進み",
                             value: "\(installer.receivedBytes * 100 / max(installer.totalBytes, 1)) パーセント",
                             track: title == nil ? Theme.page : Theme.fill)
            }
            if title == nil { buttons }
        }
        .confirmationDialog("モデルを削除しますか？", isPresented: $confirmsRemoval) {
            Button("削除", role: .destructive) { Task { await installer.remove() } }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("また使うには、\(byteLabel(installer.totalBytes)) をダウンロードし直します。会議は消えません。")
        }
    }

    private var buttons: some View {
        HStack(spacing: Space.s) {
            switch installer.state {
            case .absent: startButton("ダウンロード（\(byteLabel(installer.totalBytes))）")
            case .downloading: Button("一時停止", action: installer.pause).buttonStyle(quiet)
            case .paused, .failed:
                startButton("再開")
                removeButton
            case .installed: removeButton
            case .checking, .preparing: EmptyView()
            }
        }
    }

    @ViewBuilder
    private func startButton(_ label: String) -> some View {
        let button = Button(label, action: installer.start).buttonStyle(SurfaceButtonStyle(kind: .strong))
        if let focus { button.focused(focus, equals: .transcription) } else { button }
    }

    private var removeButton: some View {
        Button("削除") { confirmsRemoval = true }.buttonStyle(quiet).accessibilityLabel("モデルを削除")
    }

    private var quiet: SurfaceButtonStyle { SurfaceButtonStyle(kind: title == nil ? .onFill : .quiet) }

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
        case .absent: "circle"
        case .downloading, .checking, .preparing: "arrow.down.circle"
        }
    }

    private var status: String {
        let received = "\(byteLabel(installer.receivedBytes)) / \(byteLabel(installer.totalBytes))"
        return switch installer.state {
        case .absent: "まだありません。ディスクを約 \(byteLabel(HaasModelInstaller.diskBytes)) 使います。"
        case .downloading: "ダウンロード中… \(received)"
        case .paused: "一時停止中 \(received)"
        case .checking: "届いたファイルを確かめています…"
        case .preparing: "この Mac に合わせて準備しています… 1 分ほどかかることがあります。"
        case .installed: "ダウンロード済み"
        case .failed(let message): message
        }
    }
}
