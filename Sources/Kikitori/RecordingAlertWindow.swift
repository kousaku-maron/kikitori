import AppKit
import MeetingCore
import SwiftUI

/// Shows what went wrong with the recording over the other apps, also over a call in full screen. It
/// takes no focus. macOS holds back its own notifications while the screen is shared or a focus mode
/// is on, which is just when a meeting runs, and they need a permission; this needs none.
@MainActor
final class RecordingAlertWindow {
    static let shared = RecordingAlertWindow()

    private var notices: [Notice] = []
    private var panel: NSPanel?

    /// Adds `new`, unless the user looks at the app, where the page says it. Takes away what is not in `all` any more.
    func update(all: [Notice], new: [Notice]) {
        let new = Self.isAppInSight ? [] : new
        if let first = new.first {
            AccessibilityNotification.Announcement(first.spoken).post()
            NSApplication.shared.requestUserAttention(.informationalRequest)
        }
        show(notices.filter { all.contains($0) && !new.contains($0) } + new)
    }

    private func show(_ notices: [Notice]) {
        guard notices != self.notices else { return }
        self.notices = notices
        guard !notices.isEmpty else {
            panel?.orderOut(nil)
            panel = nil
            return
        }
        let panel = panel ?? Self.makePanel()
        self.panel = panel
        let host = FirstClickHost(rootView: RecordingAlertView(notices: notices, dismiss: { [weak self] notice in
            guard let self else { return }
            show(self.notices.filter { $0 != notice })
        }, open: { [weak self] in
            self?.show([])
            Self.openApp()
        }).appTypography())
        panel.contentView = host
        panel.setContentSize(host.fittingSize)
        if let screen = NSScreen.main?.visibleFrame {
            panel.setFrameTopLeftPoint(CGPoint(x: screen.maxX - panel.frame.width - Space.l, y: screen.maxY - Space.l))
        }
        panel.orderFrontRegardless()
    }

    private static var mainWindow: NSWindow? { NSApplication.shared.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true } }

    private static var isAppInSight: Bool {
        NSApplication.shared.isActive && mainWindow.map { $0.isVisible && $0.occlusionState.contains(.visible) } ?? false
    }

    private static func openApp() {
        NSApplication.shared.activate()
        mainWindow?.makeKeyAndOrderFront(nil)
    }

    private static func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.title = "録音のお知らせ"
        return panel
    }

    /// The first click presses the button, though the app is not in front.
    private final class FirstClickHost<Content: View>: NSHostingView<Content> {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }
}

struct RecordingAlertView: View {
    let notices: [Notice]
    let dismiss: (Notice) -> Void
    let open: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            ForEach(notices) { notice in
                HStack(alignment: .firstTextBaseline, spacing: Space.m) {
                    Image(systemName: notice.tone == .error ? "exclamationmark.triangle" : "info.circle")
                        .type(.icon).foregroundStyle(Theme.ink).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: Space.xs) {
                        Text(notice.title).type(.body, strong: true).foregroundStyle(Theme.ink)
                        Text(notice.text).type(.body).foregroundStyle(Theme.secondaryInk)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .ignore).accessibilityLabel(notice.spoken)
                    Button { dismiss(notice) } label: { Image(systemName: "xmark").type(.icon) }
                        .buttonStyle(SurfaceButtonStyle(kind: .plain)).help("閉じる").accessibilityLabel("閉じる")
                }
            }
            Button("\(AppEdition.current.name) を開く", action: open).buttonStyle(SurfaceButtonStyle(kind: .quiet))
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(Space.l).frame(width: 380)
        .background(RoundedRectangle(cornerRadius: Radius.bubble, style: .continuous).fill(Theme.page))
        .overlay(RoundedRectangle(cornerRadius: Radius.bubble, style: .continuous).strokeBorder(Theme.hairline))
    }
}
