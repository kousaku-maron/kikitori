import AppKit
import MeetingCore
import SwiftUI

/// What it takes to add a word of a transcript to the dictionary, and to write the meeting anew with it.
struct TermAdding {
    let book: TermBook
    let canRetranscribe: () -> Bool
    let retranscribe: () -> Void
}

/// Where 「辞書に追加…」 of a transcript leads: the sheet, and the word to correct in it.
@MainActor
final class TermPicker: ObservableObject {
    struct Request: Identifiable {
        let id = UUID()
        /// The selected text; blank when nothing was selected.
        let mistake: String
        /// The bubble the word is to be looked up in, when nothing was selected.
        let bubble: String?
    }

    @Published var request: Request?
    /// Behind the transcript, so it knows the window and the place of it.
    fileprivate let anchor = SelectionMenuAnchor()

    init() { anchor.add = { [weak self] in self?.pick(from: nil) } }

    /// Takes what is selected, but not in another bubble than `line`.
    func pick(from line: ChatLine?) {
        guard request == nil else { return }
        let selection = anchor.selection.flatMap { line == nil || $0.text == line?.text ? $0.selected : nil }
        request = Request(mistake: selection ?? "", bubble: selection == nil ? line?.text : nil)
    }
}

extension EnvironmentValues {
    /// nil where no term can be added, as during a recording.
    @Entry fileprivate var termPicker: TermPicker?
}

extension FocusedValues {
    /// 「辞書に追加…」 of the menu bar.
    @Entry var addTerm: (() -> Void)?
}

extension View {
    /// For the whole transcript. `line` is the bubble that the keyboard is on.
    @ViewBuilder
    func addsTerms(_ adding: TermAdding?, from line: ChatLine?) -> some View {
        if let adding { modifier(AddsTerms(adding: adding, line: line)) } else { self }
    }

    /// For one bubble: its right-click menu where no text is selected, and its action for VoiceOver.
    func offersTerm(from line: ChatLine) -> some View { modifier(OffersTerm(line: line)) }
}

private struct AddsTerms: ViewModifier {
    let adding: TermAdding
    let line: ChatLine?
    @StateObject private var picker = TermPicker()

    func body(content: Content) -> some View {
        content
            .environment(\.termPicker, picker)
            .background(Anchor(view: picker.anchor))
            .focusedSceneValue(\.addTerm) { picker.pick(from: line) }
            .sheet(item: $picker.request) { request in
                AddTermSheet(book: adding.book, correction: TermCorrection(mistake: request.mistake), bubble: request.bubble, canRetranscribe: adding.canRetranscribe, retranscribe: adding.retranscribe) {
                    picker.request = nil
                }
                .appTypography()
            }
    }

    private struct Anchor: NSViewRepresentable {
        let view: NSView
        func makeNSView(context: Context) -> NSView { view }
        func updateNSView(_ view: NSView, context: Context) {}
    }
}

private struct OffersTerm: ViewModifier {
    let line: ChatLine
    @Environment(\.termPicker) private var picker

    func body(content: Content) -> some View {
        if let picker {
            content
                .contextMenu { Button("辞書に追加…") { picker.pick(from: line) } }
                .accessibilityAction(named: "辞書に追加") { picker.pick(from: line) }
        } else {
            content
        }
    }
}

/// While text is selected, a right-click on it opens the menu of AppKit's text view, and SwiftUI's
/// `contextMenu` never comes up. This puts 「辞書に追加…」 first in that menu.
final class SelectionMenuAnchor: NSView {
    /// A test looks at the menu instead, because one that is open waits for the mouse.
    static var show: (NSMenu, NSEvent, NSView) -> Void = NSMenu.popUpContextMenu(_:with:for:)
    var add: () -> Void = {}
    private var monitor: Any?

    /// The text view that SwiftUI puts over a `Text` in which something was selected.
    private var editor: NSTextView? {
        guard let editor = window?.firstResponder as? NSTextView, let text = editor.delegate as? NSTextField, !text.isEditable,
              bounds.intersects(convert(editor.bounds, from: editor)) else { return nil }
        return editor
    }

    /// The selected letters and the whole text they are in.
    var selection: (selected: String, text: String)? {
        guard let editor, let range = Range(editor.selectedRange(), in: editor.string) else { return nil }
        let selected = editor.string[range].trimmingCharacters(in: .whitespacesAndNewlines)
        return selected.isEmpty ? nil : (selected, editor.string)
    }

    override func viewDidMoveToWindow() {
        monitor.map(NSEvent.removeMonitor)
        monitor = window == nil ? nil : NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) { [weak self] event in
            MainActor.assumeIsolated { self?.showsMenu(for: event) ?? false } ? nil : event
        }
    }

    private func showsMenu(for event: NSEvent) -> Bool {
        guard event.type == .rightMouseDown || event.modifierFlags.contains(.control), let window, event.window === window, let editor,
              editor.bounds.contains(editor.convert(event.locationInWindow, from: nil)), let menu = editor.menu(for: event), selection != nil else { return false }
        let item = NSMenuItem(title: "辞書に追加…", action: #selector(addSelection), keyEquivalent: "")
        item.target = self
        menu.insertItem(item, at: 0)
        menu.insertItem(.separator(), at: 1)
        Self.show(menu, event, editor)
        return true
    }

    @objc private func addSelection() { add() }
}

/// The mistake, and how it is written. Return adds it, Esc leaves. Afterwards the meeting can be
/// written anew, which never starts by itself.
struct AddTermSheet: View {
    @ObservedObject var book: TermBook
    let bubble: String?
    let canRetranscribe: () -> Bool
    let retranscribe: () -> Void
    let close: () -> Void
    @State private var correction: TermCorrection
    /// Why the last try added nothing.
    @State private var refusal: String?
    @State private var added: Term?
    @FocusState private var focus: Field?

    private enum Field { case mistake, written, readings, close }

    /// `added` sets the opening state, for rendering previews.
    init(book: TermBook, correction: TermCorrection, bubble: String? = nil, added: Term? = nil,
         canRetranscribe: @escaping () -> Bool, retranscribe: @escaping () -> Void, close: @escaping () -> Void) {
        self.book = book
        self.bubble = bubble
        self.canRetranscribe = canRetranscribe
        self.retranscribe = retranscribe
        self.close = close
        _correction = State(initialValue: correction)
        _added = State(initialValue: added)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            if let added { done(added) } else { form }
        }
        .padding(Space.xl)
        .frame(width: 420, alignment: .leading)
        .background(Theme.page)
        .onExitCommand(perform: close)
    }

    @ViewBuilder
    private var form: some View {
        Text("辞書に追加").type(.reading, strong: true).foregroundStyle(Theme.ink).accessibilityAddTraits(.isHeader)
        if let bubble {
            Text(bubble).type(.body).foregroundStyle(Theme.secondaryInk).lineLimit(6).fixedSize(horizontal: false, vertical: true)
        }
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: Space.l, verticalSpacing: Space.m) {
            row("書き間違い", "文字起こしにある書き方", $correction.mistake, .mistake)
            row("正しい書き方", "辞書に入れる書き方", $correction.written, .written)
            row("読み", "なくても足せます", $correction.readings, .readings)
        }
        .onChange(of: correction) { refusal = nil }
        if let refusal { SettingsWarning(refusal) } else if let note { SettingsNote(note) }
        HStack(spacing: Space.s) {
            Spacer(minLength: 0)
            Button("キャンセル", action: close).buttonStyle(SurfaceButtonStyle()).keyboardShortcut(.cancelAction)
            Button("追加", action: add).buttonStyle(SurfaceButtonStyle(kind: .strong)).keyboardShortcut(.defaultAction)
        }
        .takesKeyboard { focus = correction.mistake.isEmpty ? .mistake : .written }
    }

    private func row(_ label: String, _ placeholder: String, _ text: Binding<String>, _ field: Field) -> some View {
        GridRow {
            Text(label).type(.body).foregroundStyle(Theme.faintInk).accessibilityHidden(true)
            PlaceholderField(label: label, placeholder: placeholder, text: text)
                .foregroundStyle(Theme.ink)
                .focused($focus, equals: field)
                .onSubmit { if field == .mistake { focus = .written } else { add() } }
        }
    }

    /// What adding it changes beside this one place.
    private var note: String? {
        let mistake = correction.mistake.trimmingCharacters(in: .whitespacesAndNewlines)
        if let known = correction.known(in: book.list) { return "登録済みの「\(known.written)」の読みに足します。" }
        if let rival = correction.rival(in: book.list) { return "「\(mistake)」は「\(rival.written)」になる言葉です。追加すると、これからはこちらになります。" }
        if correction.isShortHiragana { return "短いひらがなは、ふつうの文を変えないよう、直らないことがあります。" }
        return mistake.isEmpty ? nil : "「\(mistake)」と出た所は、どこでも直します。"
    }

    private func add() {
        switch correction.term(for: book.list) {
        case .success(let term): save(term)
        // The last try may have reached the list and not the disk.
        case .failure(.alreadyThere(let term)) where book.error != nil: save(term)
        case .failure(let problem): refuse(problem.reason)
        }
    }

    private func save(_ term: Term) {
        book.update { $0.add(term) }
        if let error = book.error { return refuse(error.spoken) }
        added = term
        AccessibilityNotification.Announcement("\(term.written) を辞書に追加しました").post()
    }

    private func refuse(_ reason: String) {
        refusal = reason
        AccessibilityNotification.Announcement(reason).post()
    }

    @ViewBuilder
    private func done(_ term: Term) -> some View {
        let canRetranscribe = canRetranscribe()
        VStack(alignment: .leading, spacing: Space.xs) {
            Text("「\(term.written)」を辞書に追加しました").type(.reading, strong: true).foregroundStyle(Theme.ink)
            Text(canRetranscribe ? "次の録音から効きます。この会議は、清書し直すと変わります。" : "次の録音から効きます。").type(.body).foregroundStyle(Theme.secondaryInk)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        HStack(spacing: Space.s) {
            Spacer(minLength: 0)
            if canRetranscribe {
                // A key of its own: on macOS 15 the keyboard may not reach a button that has just come up.
                Button {
                    close()
                    retranscribe()
                } label: {
                    HStack(spacing: Space.s) {
                        Text("この会議を清書し直す")
                        KeyHint(key: "⌘return")
                    }
                }
                .buttonStyle(SurfaceButtonStyle())
                .keyboardShortcut(.return, modifiers: .command)
                .accessibilityLabel("この会議を清書し直す")
            }
            Button("閉じる", action: close).buttonStyle(SurfaceButtonStyle(kind: .strong)).keyboardShortcut(.defaultAction).focused($focus, equals: .close)
        }
        // The text field that had the keyboard is gone, and without a new place Tab would go nowhere.
        .takesKeyboard { focus = .close }
    }
}

private extension TermCorrection.Problem {
    var reason: String {
        switch self {
        case .nothingWritten: "正しい書き方を入れてください。"
        case .sameAsWritten: "書き間違いと正しい書き方が同じです。"
        case .severalReadings: "「、」や「;」をまたぐ言葉は登録できません。書き間違いを短くしてください。"
        case .alreadyThere(let term): "「\(term.written)」に、もう入っています。"
        }
    }
}
