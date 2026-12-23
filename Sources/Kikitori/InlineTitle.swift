import SwiftUI

/// A title that can be typed over in place. It never looks like a text field: no box on
/// hover or while editing, only the text cursor. Return or a click elsewhere saves; Esc puts
/// the old title back. A blank title is saved as nil, which brings back the default made
/// from the date. From the keyboard: Tab to it and press Space, or change `editRequest`.
struct InlineTitle: View {
    let title: String
    let role: TextRole
    let strong: Bool
    /// Each new value starts editing, so a menu or a key elsewhere can.
    let editRequest: Int
    /// What is being named, for the tooltip and VoiceOver.
    let subject: String
    /// The width of the text field, where the row around it does not set one.
    let fieldWidth: CGFloat?
    let save: (String?) -> Void
    /// Return or Esc ended the typing, so the page can take the keyboard back. A click elsewhere
    /// has already given it to something.
    let finished: () -> Void
    @State private var editing: Bool
    @State private var draft: String
    /// What the editing started from. The title may change meanwhile.
    @State private var original: String
    @State private var cursorPushed = false

    /// `editing` starts in the text field, for rendering previews.
    init(_ title: String, role: TextRole, strong: Bool = true, editing: Bool = false, editRequest: Int = 0,
         subject: String = "題名", fieldWidth: CGFloat? = nil,
         finished: @escaping () -> Void = {}, save: @escaping (String?) -> Void) {
        self.title = title
        self.role = role
        self.strong = strong
        self.editRequest = editRequest
        self.subject = subject
        self.fieldWidth = fieldWidth
        self.finished = finished
        self.save = save
        _editing = State(initialValue: editing)
        _draft = State(initialValue: title)
        _original = State(initialValue: title)
    }

    var body: some View {
        Group {
            if editing {
                NameField(subject, text: $draft, submit: { commit(); finished() }, cancel: { editing = false; finished() },
                          leave: { if editing { commit() } }, arrive: { DispatchQueue.main.async(execute: caretToEnd) })
                    .frame(width: fieldWidth)
            } else {
                Button(action: begin) {
                    Text(title).lineLimit(1).contentShape(Rectangle())
                }
                .buttonStyle(TitleButtonStyle())
                .help("クリックして\(subject)を変える")
                .accessibilityLabel(title)
                .accessibilityHint("\(subject)を変える")
                .accessibilityAddTraits(.isHeader)
            }
        }
        .type(role, strong: strong).foregroundStyle(strong ? Theme.ink : Theme.secondaryInk)
        .claimsSpaceKey(editing)
        .preference(key: DeleteKeyClaim.self, value: editing)
        .onChange(of: editRequest) { begin() }
        // The hover lives on the Group so it outlasts the swap between Text and TextField.
        .onHover { inside in
            guard inside != cursorPushed else { return }
            if inside { NSCursor.iBeam.push() } else { NSCursor.pop() }
            cursorPushed = inside
        }
        .onDisappear {
            if cursorPushed { NSCursor.pop(); cursorPushed = false }
            // The page can go while the title is being typed, as when the recording stops.
            if editing { commit() }
        }
    }

    private func begin() {
        guard !editing else { return }
        (draft, original) = (title, title)
        editing = true
    }

    /// Focus selects the whole title; a caret at the end keeps the text looking as it did.
    private func caretToEnd() {
        for case let editor as NSTextView in NSApp.windows.map(\.firstResponder) where editor.string == draft {
            editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
        }
    }

    private func commit() {
        editing = false
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != original else { return }
        save(trimmed.isEmpty ? nil : trimmed)
    }
}

/// The text field that comes up in place of a name, with the keyboard. Its focus is its own, so that
/// none is left over the next time it comes up.
struct NameField: View {
    private let label: String
    @Binding private var text: String
    private let submit, cancel, leave, arrive: () -> Void
    @FocusState private var focused: Bool

    /// `leave` is for a click elsewhere, and may also come after `submit` or `cancel`.
    init(_ label: String, text: Binding<String>, submit: @escaping () -> Void, cancel: @escaping () -> Void,
         leave: @escaping () -> Void, arrive: @escaping () -> Void = {}) {
        self.label = label
        _text = text
        (self.submit, self.cancel, self.leave, self.arrive) = (submit, cancel, leave, arrive)
    }

    var body: some View {
        TextField(label, text: $text)
            .textFieldStyle(.plain)
            .focused($focused)
            .onSubmit(submit)
            .onExitCommand(perform: cancel)
            .background(KeyboardGiver())
            .onChange(of: focused) { _, isFocused in isFocused ? arrive() : leave() }
    }
}

/// Gives the keyboard to the text field it is behind. macOS 15 often drops a `FocusState` set while
/// the field comes up, mostly when something else has the keyboard. AppKit always does as it is told,
/// and SwiftUI follows it, as after a click on the field.
private struct KeyboardGiver: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Anchor() }

    func updateNSView(_ view: NSView, context: Context) {}

    private final class Anchor: NSView {
        override func viewDidMoveToWindow() {
            guard window != nil else { return }
            // The field may come into the window after what is behind it.
            DispatchQueue.main.async { [weak self] in self?.give() }
        }

        private func give() {
            var around = superview
            while let view = around {
                if let field = Self.field(in: view) {
                    window?.makeFirstResponder(field)
                    return
                }
                around = view.superview
            }
        }

        private static func field(in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.isEditable { return field }
            return view.subviews.lazy.compactMap { field(in: $0) }.first
        }
    }
}

/// Text that looks like text, with a ring when focused.
private struct TitleButtonStyle: PrimitiveButtonStyle {
    private struct Face: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View { configuration.label }
    }

    func makeBody(configuration: Configuration) -> some View {
        KeyboardButton(configuration: configuration, face: Face(), radius: Radius.field, ringInset: -Space.xs)
    }
}
