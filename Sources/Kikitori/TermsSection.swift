import AppKit
import SwiftUI

/// The terms in the settings: one line to add to, and below it the terms, the newest first. All of it
/// looks like text and is typed over in place, without boxes, as the title of a meeting is.
struct TermsSection: View {
    @ObservedObject var book: TermBook
    /// Only the model on this Mac takes the terms.
    let model: TranscriptionModel
    /// How many show before the user asks for the rest, so that the settings below stay near.
    static let fewest = 8
    @State private var showsAll = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            note("名前や用語を、ここに書いたとおりに文字にします。読みは、なくても足せますが、あると効きやすくなります。いくつもあるときは「、」で区切ります。")
            if model.provider != .thisMac {
                Label("用語が効くのは、\(TranscriptionModel.haas.name) を選んだときだけです。", systemImage: "info.circle")
                    .type(.caption).foregroundStyle(Theme.secondaryInk).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 0) {
                NewTermRow { term in
                    book.update { $0.add(term) }
                    AccessibilityNotification.Announcement("\(term.written) を足しました").post()
                }
                ForEach(shown) { term in
                    TermRow(term: term, save: { changed in book.update { $0.replace(term.id, with: changed) } },
                            remove: { book.update { $0.remove(term.id) } })
                }
            }
            if terms.count > shown.count {
                Button("\(terms.count) 件をすべて表示") { showsAll = true }.buttonStyle(SurfaceButtonStyle(kind: .plain))
            } else if showsAll, terms.count > Self.fewest {
                Button("新しい \(Self.fewest) 件だけを表示") { showsAll = false }.buttonStyle(SurfaceButtonStyle(kind: .plain))
            }
            if let error = book.error { NoticeBanner(notice: error) }
            note("変えた用語は、次の録音から効きます。前の会議は「清書し直す」で変わります。用語の一覧は、この Mac の外に出ません。")
        }
    }

    private var terms: [Term] { book.list.terms }
    private var shown: ArraySlice<Term> { showsAll ? terms[...] : terms.prefix(Self.fewest) }

    private func note(_ text: String) -> some View {
        Text(text).type(.caption).foregroundStyle(Theme.faintInk).fixedSize(horizontal: false, vertical: true)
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
        TermLine(written: $written, readings: $readings, focus: $focus, writtenPrompt: "用語を足す", name: "足す用語", submit: {
            if focus == .written, !written.trimmingCharacters(in: .whitespaces).isEmpty {
                focus = .readings
            } else {
                commit()
                focus = .written
            }
        }, cancel: { (written, readings) = ("", "") }, leave: commit) {
            Button {
                commit()
                focus = .written
            } label: { Image(systemName: "plus").type(.icon).foregroundStyle(Theme.faintInk) }
                .buttonStyle(IconButtonStyle())
                .help("用語を足す").accessibilityLabel("用語を足す")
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
            mark.frame(width: Self.markWidth)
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

    private static var markWidth: CGFloat { 28 }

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
