import AppKit
import MeetingCore
import SwiftUI

/// The dictionary: one line to add a term to, and below it the terms, the newest first. All of it
/// looks like text and is typed over in place, without boxes, as the title of a meeting is. The line
/// to add to stays where it is, and the terms scroll under it.
struct DictionaryPage: View {
    @ObservedObject var book: TermBook
    @Binding var query: String
    /// From how many on they are searched rather than looked through.
    static let many = 10

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            SettingsNote("名前や用語を、ここに書いたとおりに文字にします。次の録音から効き、前の会議は「清書し直す」で変わります。この Mac の外には出ません。")
            NewTermRow { term in
                query = ""
                book.update { $0.add(term) }
                AccessibilityNotification.Announcement("\(term.written) を足しました").post()
            }
        }
        .padding(.horizontal, SettingsView.margin)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.hairline).frame(height: 1).padding(.horizontal, SettingsView.margin).offset(y: Space.xs) }
        if book.list.terms.isEmpty { example } else { list }
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                let found = book.list.terms(matching: query)
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(found) { term in
                        TermRow(term: term, save: { changed in book.update { $0.replace(term.id, with: changed) } },
                                remove: { book.update { $0.remove(term.id) } })
                    }
                    if found.isEmpty { SettingsNote("「\(query)」は見つかりません。").padding(.top, Space.s) }
                }
                .padding(.horizontal, SettingsView.margin).padding(.bottom, Space.xl)
            }
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: book.list.terms.first?.id) { _, first in if let first { proxy.scrollTo(first, anchor: .top) } }
        }
        .onDisappear { query = "" }
    }

    private var example: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            Eyebrow(text: "例")
            HStack(spacing: Space.m) {
                Text("青葉台").foregroundStyle(Theme.secondaryInk).frame(maxWidth: .infinity, alignment: .leading)
                Text("あおばだい").foregroundStyle(Theme.faintInk).frame(maxWidth: .infinity, alignment: .leading)
                Spacer(minLength: 0).frame(width: TermLine<EmptyView>.markWidth)
            }
            .type(.body).padding(.top, Space.xs)
            SettingsNote("「あおばだい」と話した所が、「青葉大」などではなく「青葉台」になります。読みは、なくても足せます。いくつもあるときは「、」で区切ります。")
        }
        .padding(.horizontal, SettingsView.margin).padding(.top, Space.s)
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

/// Finds a term by how it is written or said. ⌘F goes there, and Esc shows them all again.
struct TermSearch: View {
    @Binding var query: String
    let count: Int
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: Space.xs) {
            Image(systemName: "magnifyingglass").type(.icon).foregroundStyle(Theme.faintInk).accessibilityHidden(true)
            TextField("用語を探す", text: $query, prompt: Text(""))
                .textFieldStyle(.plain).type(.body).foregroundStyle(Theme.ink)
                .focused($isFocused)
                .onExitCommand { query = "" }
                .accessibilityLabel("用語を探す")
                .background(alignment: .leading) {
                    // The system draws its own placeholder too faint to read.
                    if query.isEmpty { Text("\(count) 件から探す").type(.body, digits: true).foregroundStyle(Theme.faintInk).lineLimit(1).accessibilityHidden(true) }
                }
        }
        .padding(.horizontal, Space.m).frame(width: 200).frame(minHeight: Size.control)
        .background(RoundedRectangle(cornerRadius: Radius.field, style: .continuous).fill(Theme.fill))
        .background { Button("用語を探す") { isFocused = true }.keyboardShortcut("f").opacity(0).accessibilityHidden(true).focusable(false) }
    }
}

private enum TermField { case written, readings }

/// Return goes from the word to its reading, and from there adds the term and starts the next one.
/// A click elsewhere adds it too.
private struct NewTermRow: View {
    let add: (Term) -> Void
    @State private var written = ""
    @State private var readings = ""
    @FocusState private var focus: TermField?

    var body: some View {
        TermLine(written: $written, readings: $readings, focus: $focus, writtenPrompt: "＋ 用語を足す", name: "足す用語", submit: {
            if focus == .written, !written.trimmingCharacters(in: .whitespaces).isEmpty {
                focus = .readings
            } else {
                commit()
                focus = .written
            }
        }, cancel: { (written, readings) = ("", "") }, leave: commit) {
            if !written.isEmpty {
                Button {
                    commit()
                    focus = .written
                } label: { Image(systemName: "return").type(.icon).foregroundStyle(Theme.faintInk) }
                    .buttonStyle(IconButtonStyle())
                    .help("用語を足す").accessibilityLabel("用語を足す")
            }
        }
    }

    private func commit() {
        guard let term = Term(written: written, readings: readings) else { return }
        (written, readings) = ("", "")
        add(term)
    }
}

/// Return or a click elsewhere saves; Esc puts the old text back, and so does leaving the word blank.
private struct TermRow: View {
    let term: Term
    let save: (Term) -> Void
    let remove: () -> Void
    @State private var written: String
    @State private var readings: String
    @FocusState private var focus: TermField?

    init(term: Term, save: @escaping (Term) -> Void, remove: @escaping () -> Void) {
        (self.term, self.save, self.remove) = (term, save, remove)
        _written = State(initialValue: term.written)
        _readings = State(initialValue: term.readingsText)
    }

    var body: some View {
        TermLine(written: $written, readings: $readings, focus: $focus, writtenPrompt: "", name: term.written, submit: {
            commit()
            focus = nil
        }, cancel: {
            reset()
            focus = nil
        }, leave: commit) {
            Button(action: remove) { Image(systemName: "xmark").type(.icon).foregroundStyle(Theme.faintInk) }
                .buttonStyle(IconButtonStyle())
                .help("\(term.written) を削除").accessibilityLabel("\(term.written) を削除")
        }
        .onChange(of: term) { reset() }
    }

    private func reset() { (written, readings) = (term.written, term.readingsText) }

    private func commit() {
        guard let changed = Term(written: written, readings: readings) else { return reset() }
        if changed.written != term.written || changed.readings != term.readings { save(changed) } else { reset() }
    }
}

/// A word and its readings side by side. `leave` is called when neither is being typed any more.
private struct TermLine<Mark: View>: View {
    @Binding var written: String
    @Binding var readings: String
    @FocusState.Binding var focus: TermField?
    let writtenPrompt: String
    /// Whose fields these are, for VoiceOver.
    let name: String
    let submit: () -> Void
    let cancel: () -> Void
    let leave: () -> Void
    @ViewBuilder let mark: Mark
    @State private var hovering = false

    var body: some View {
        HStack(spacing: Space.m) {
            field(writtenPrompt, "書き方", $written, .written, Theme.ink).frame(maxWidth: .infinity)
            field("読み", "読み", $readings, .readings, Theme.secondaryInk).frame(maxWidth: .infinity)
            // Without a mark its place stays, so that the readings of all lines start together.
            ZStack { mark }.frame(width: Self.markWidth)
        }
        .padding(.horizontal, Space.m)
        .frame(minHeight: Size.control)
        .background(RoundedRectangle(cornerRadius: Radius.row, style: .continuous).fill(focus != nil ? Theme.fill : hovering ? Theme.hover : .clear))
        .onHover { hovering = $0 }
        .padding(.horizontal, -Space.m)
        .onChange(of: focus) { old, new in
            // Between two fields of the line there may be a moment without focus.
            if old != nil, new == nil { DispatchQueue.main.async { if focus == nil { leave() } } }
        }
        .onDisappear(perform: leave)
    }

    static var markWidth: CGFloat { 28 }

    private func field(_ prompt: String, _ label: String, _ text: Binding<String>, _ field: TermField, _ color: Color) -> some View {
        TextField(label, text: text, prompt: Text(""))
            .textFieldStyle(.plain).type(.body).foregroundStyle(color)
            .focused($focus, equals: field)
            .onSubmit(submit)
            .onExitCommand(perform: cancel)
            .background(alignment: .leading) {
                // The system draws its own placeholder too faint to read.
                if text.wrappedValue.isEmpty {
                    Text(prompt).type(.body).foregroundStyle(Theme.faintInk).lineLimit(1).accessibilityHidden(true)
                }
            }
            .accessibilityLabel("\(name)の\(label)")
    }
}

/// A small symbol to press, with a target larger than it looks.
private struct IconButtonStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        KeyboardButton(configuration: configuration, face: Face(), radius: Radius.pill, ringInset: Space.xs)
    }

    private struct Face: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.frame(width: 28, height: 28).contentShape(Rectangle()).opacity(configuration.isPressed ? 0.6 : 1)
        }
    }
}
