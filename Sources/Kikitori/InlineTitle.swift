import SwiftUI

/// A title that can be typed over in place. It never looks like a text field: no box on
/// hover or while editing, only the text cursor. Return or a click elsewhere saves; Esc puts
/// the old title back. A blank title is saved as nil, which brings back the default made
/// from the date.
struct InlineTitle: View {
    let title: String
    let font: Font
    let save: (String?) -> Void
    @State private var editing: Bool
    @State private var draft: String
    @State private var cursorPushed = false
    @FocusState private var focused: Bool

    /// `editing` starts in the text field, for rendering previews.
    init(_ title: String, font: Font, editing: Bool = false, save: @escaping (String?) -> Void) {
        self.title = title
        self.font = font
        self.save = save
        _editing = State(initialValue: editing)
        _draft = State(initialValue: title)
    }

    var body: some View {
        Group {
            if editing {
                TextField("題名", text: $draft)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit(commit)
                    .onExitCommand { editing = false }
                    .onAppear { focused = true }
                    .onChange(of: focused) { _, isFocused in
                        if isFocused { DispatchQueue.main.async(execute: caretToEnd) } else if editing { commit() }
                    }
            } else {
                Text(title).lineLimit(1)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        draft = title
                        editing = true
                    }
                    .help("クリックして題名を変える")
            }
        }
        .font(font).foregroundStyle(Theme.ink)
        // The hover lives on the Group so it outlasts the swap between Text and TextField.
        .onHover { inside in
            guard inside != cursorPushed else { return }
            if inside { NSCursor.iBeam.push() } else { NSCursor.pop() }
            cursorPushed = inside
        }
        .onDisappear { if cursorPushed { NSCursor.pop(); cursorPushed = false } }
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
        guard trimmed != title else { return }
        save(trimmed.isEmpty ? nil : trimmed)
    }
}
