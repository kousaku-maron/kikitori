import AppKit
import SwiftUI

/// A text field without a box, with the app's own placeholder: the system draws its own too faint to
/// read, and takes no color for it. Every field with a placeholder is one of these.
struct PlaceholderField: View {
    /// What VoiceOver calls the field.
    let label: String
    let placeholder: String
    @Binding var text: String
    var isSecret = false
    /// Gives the numbers of the placeholder one width.
    var digits = false
    var role = TextRole.body
    /// What the field shows while a word is being converted, which `text` does not have yet.
    @State private var unconfirmed: String?

    var body: some View {
        Group {
            if isSecret { SecureField(label, text: $text, prompt: Text("")) } else { TextField(label, text: $text, prompt: Text("")) }
        }
        .textFieldStyle(.plain).type(role)
        .background(alignment: .leading) {
            if (unconfirmed ?? text).isEmpty {
                Text(placeholder).type(role, digits: digits).foregroundStyle(Theme.faintInk)
                    // Smaller when the field is too narrow, but not when it is a little too low.
                    .lineLimit(1).minimumScaleFactor(0.7).fixedSize(horizontal: false, vertical: true)
                    .accessibilityHidden(true)
            }
        }
        .background(ConversionWatcher { unconfirmed = $0 })
        .accessibilityLabel(label)
    }
}

/// Tells what the text field in front of it shows while an input method, such as the Japanese one,
/// converts a word in it, and nil once there is nothing left to confirm. SwiftUI keeps such a word
/// from the field's binding, but AppKit tells of every letter.
private struct ConversionWatcher: NSViewRepresentable {
    let tell: (String?) -> Void

    func makeNSView(context: Context) -> Anchor { Anchor() }

    func updateNSView(_ view: Anchor, context: Context) { view.tell = tell }

    final class Anchor: NSView {
        var tell: ((String?) -> Void)?

        init() {
            super.init(frame: .zero)
            NotificationCenter.default.addObserver(self, selector: #selector(textChanged), name: NSControl.textDidChangeNotification, object: nil)
        }

        required init?(coder: NSCoder) { fatalError("made in code only") }

        @objc private func textChanged(_ notification: Notification) {
            guard let field = notification.object as? NSTextField, let window, field.window === window,
                  let editor = field.currentEditor() as? NSTextView else { return }
            let middle = convert(CGPoint(x: field.bounds.midX, y: field.bounds.midY), from: field)
            if bounds.contains(middle) { tell?(editor.hasMarkedText() ? editor.string : nil) }
        }
    }
}
