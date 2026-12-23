import AppKit
import SwiftUI

/// Where a view takes the space bar for itself, the 録音 shortcut must not fire.
struct SpaceKeyClaim: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

/// While a name is being typed or a folder is chosen, ⌘⌫ is theirs, and must not delete meetings.
struct DeleteKeyClaim: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

/// Whether the user is moving around with Tab and the arrow keys. Focus is drawn only then, so
/// a click leaves no ring behind and the space bar stays the 録音 shortcut.
@MainActor
final class KeyboardNavigation: ObservableObject {
    static let shared = KeyboardNavigation()
    @Published private(set) var isActive = false
    private var monitor: Any?

    private init() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            MainActor.assumeIsolated { self?.note(event) }
            return event
        }
    }

    private func note(_ event: NSEvent) {
        let tabAndArrows: Set<UInt16> = [48, 123, 124, 125, 126]
        let active = event.type == .keyDown ? isActive || tabAndArrows.contains(event.keyCode) : false
        if active != isActive { isActive = active }
    }
}

/// Call this before a text field comes up in place of what it names. On macOS 15 the field does not
/// get the keyboard it asks for in `onAppear` while something else holds it, and letting go once
/// the field is up is too late.
@MainActor
func letGoOfKeyboard() {
    NSApp.windows.first(where: \.isKeyWindow)?.makeFirstResponder(nil)
}

extension EnvironmentValues {
    /// Draws focus as if the window were active, for rendering previews.
    @Entry var previewsFocus = false
}

extension View {
    /// The app's focus mark: a 2pt ring in the accent, 2pt outside the shape and concentric
    /// with it. `inset` moves the shape's edge in, or out when negative.
    func focusRing(_ visible: Bool, radius: CGFloat, inset: CGFloat = 0) -> some View {
        overlay {
            if visible {
                let gap: CGFloat = 4
                RoundedRectangle(cornerRadius: radius + gap, style: radius == Radius.pill ? .circular : .continuous)
                    .strokeBorder(Theme.accent, lineWidth: 2)
                    .padding(inset - gap)
                    .allowsHitTesting(false)
            }
        }
    }

    func claimsSpaceKey(_ claims: Bool) -> some View { preference(key: SpaceKeyClaim.self, value: claims) }

    /// Calls `take` when the view has come into the window, to put its part of the page in focus.
    /// `isWanted` counts only at that moment.
    func takesKeyboard(if isWanted: Bool = true, _ take: @escaping () -> Void) -> some View {
        background(KeyboardTaker(take: isWanted ? take : nil))
    }
}

/// A page that goes away can stay the window's first responder. On macOS 15 SwiftUI then ignores
/// every change of a `FocusState`, at any later time, so the window lets go of it first. A request
/// made while the page is still being put up is lost, so both wait until that is done.
private struct KeyboardTaker: NSViewRepresentable {
    let take: (() -> Void)?

    func makeNSView(context: Context) -> NSView {
        let view = Anchor()
        view.take = take
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}

    private final class Anchor: NSView {
        var take: (() -> Void)?

        override func viewDidMoveToWindow() {
            guard let window, let take else { return }
            DispatchQueue.main.async {
                window.makeFirstResponder(nil)
                take()
            }
        }
    }
}

/// A button every key press can reach. macOS lets Tab stop at standard buttons only when the
/// user has turned on keyboard navigation in System Settings; here Tab always does, and Space
/// or Return presses. `face` draws it. A button focused by a click shows no ring and leaves the
/// keys alone.
struct KeyboardButton<Face: ButtonStyle>: View {
    let configuration: PrimitiveButtonStyleConfiguration
    let face: Face
    let radius: CGFloat
    var ringInset: CGFloat = 0
    @FocusState private var focused: Bool
    @ObservedObject private var navigation = KeyboardNavigation.shared
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(role: configuration.role, action: configuration.trigger) { configuration.label }
            .buttonStyle(face)
            .focusable(false)
            .focusRing(showsFocus, radius: radius, inset: ringInset)
            .focusable(isEnabled)
            .focused($focused)
            .focusEffectDisabled()
            .onKeyPress(keys: [.space, .return], phases: .down) { _ in
                guard showsFocus else { return .ignored }
                configuration.trigger()
                return .handled
            }
            .claimsSpaceKey(showsFocus)
    }

    private var showsFocus: Bool { focused && navigation.isActive }
}
