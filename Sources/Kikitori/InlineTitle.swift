import SwiftUI

/// A title that turns into a text field when clicked. Hovering shows a faint surface and a
/// pencil. Return or a click elsewhere saves; Esc puts the old title back. A blank title is
/// saved as nil, which brings back the default made from the date.
struct InlineTitle: View {
    let title: String
    let font: Font
    let save: (String?) -> Void
    @State private var editing: Bool
    @State private var draft: String
    @State private var hovering = false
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
                    .onChange(of: focused) { _, isFocused in if !isFocused, editing { commit() } }
            } else {
                HStack(spacing: Space.s) {
                    Text(title).lineLimit(1)
                    Image(systemName: "pencil").font(Typography.icon).foregroundStyle(Theme.faintInk)
                        .opacity(hovering ? 1 : 0)
                }
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
                .onTapGesture {
                    draft = title
                    editing = true
                }
                .help("クリックして題名を変える")
            }
        }
        .font(font).foregroundStyle(Theme.ink)
        .padding(.horizontal, Space.xs).padding(.vertical, 2)
        .background(RoundedRectangle(cornerRadius: Radius.control - 2, style: .continuous)
            .fill(editing ? Theme.control : hovering ? Theme.control.opacity(0.6) : .clear))
        .overlay(RoundedRectangle(cornerRadius: Radius.control - 2, style: .continuous)
            .strokeBorder(editing ? Theme.hairline : .clear))
        .padding(.horizontal, -Space.xs)
    }

    private func commit() {
        editing = false
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != title else { return }
        save(trimmed.isEmpty ? nil : trimmed)
    }
}
