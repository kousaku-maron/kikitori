import AppKit
import MeetingCore
import SwiftUI

/// Takes the place of the list's title. The arrow keys move through the results while the cursor stays
/// here, Return opens one, and Esc goes back to the list.
struct MeetingSearchField: View {
    @ObservedObject var search: MeetingSearch
    @Binding var selection: MeetingSelection
    /// Comes once the field has let go of the keyboard.
    let close: () -> Void
    @FocusState private var isFocused: Bool

    var body: some View {
        ZStack {
            // As high as the title, so that nothing below moves.
            Text("会議").type(.title).hidden()
            field
        }
    }

    private var field: some View {
        HStack(spacing: Space.s) {
            Image(systemName: "magnifyingglass").type(.icon).foregroundStyle(Theme.faintInk).accessibilityHidden(true)
            PlaceholderField(label: "会議を探す", placeholder: "題名、参加者、発言から探す", text: $search.text, role: .reading)
                .foregroundStyle(Theme.ink)
                .focused($isFocused)
                .background(KeyboardGiver())
                .background(WindowTeller { search.window = $0 })
                .onSubmit { if let row = search.chosen { search.go(to: row, in: $selection) } }
                .onExitCommand(perform: leave)
                .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                    // The arrow keys also choose among the words of a conversion.
                    guard search.found != nil, (search.window?.firstResponder as? NSTextView)?.hasMarkedText() != true else { return .ignored }
                    search.step(press.key == .upArrow ? -1 : 1)
                    return .handled
                }
            Button(action: leave) { Image(systemName: "xmark").type(.icon).foregroundStyle(Theme.faintInk) }
                .buttonStyle(IconButtonStyle())
                .help("一覧に戻る（esc）").accessibilityLabel("一覧に戻る")
                .padding(.trailing, -Space.s)
        }
        .background {
            Group {
                Button("会議を探す") { isFocused = true }.keyboardShortcut("f")
                // In the field Esc may end a conversion, which the field knows.
                Button("一覧に戻る", action: leave).keyboardShortcut(isFocused ? nil : KeyboardShortcut(.escape, modifiers: []))
            }
            .opacity(0).accessibilityHidden(true).focusable(false)
        }
    }

    private func leave() { search.leaveField(close) }
}

private extension MeetingSearch {
    func go(to row: Row, in selection: Binding<MeetingSelection>) {
        // More lines come up below, and the cursor stays.
        if case .more = row { return choose(row, in: &selection.wrappedValue) }
        leaveField { self.choose(row, in: &selection.wrappedValue) }
    }
}

/// Tells which window it is in.
private struct WindowTeller: NSViewRepresentable {
    let tell: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = Anchor()
        view.tell = tell
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}

    private final class Anchor: NSView {
        var tell: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() { if let window { tell?(window) } }
    }
}

/// The button that opens the search, in the corner of the list.
struct MeetingSearchButton: View {
    let open: () -> Void
    @Environment(\.textSize) private var textSize

    var body: some View {
        Button(action: open) { Image(systemName: "magnifyingglass").type(.icon).foregroundStyle(Theme.secondaryInk) }
            .buttonStyle(IconButtonStyle())
            .keyboardShortcut("f")
            .help("会議を探す（⌘F）").accessibilityLabel("会議を探す")
            .padding(.trailing, -Space.s)
            // In the middle of the title's letters.
            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + TextRole.title.size(textSize) * 0.36 }
    }
}

/// The meetings that have all the words, the newest first, each with the lines that have them.
struct MeetingSearchResults: View {
    let found: MeetingSearch.Found
    @ObservedObject var search: MeetingSearch
    @Binding var selection: MeetingSelection
    @Environment(\.textSize) private var textSize
    @Environment(\.previewToday) private var previewToday

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if found.results.isEmpty {
                        Text("「\(search.text.trimmingCharacters(in: .whitespacesAndNewlines))」は見つかりません。")
                            .type(.body).foregroundStyle(Theme.faintInk).lineLimit(1).padding(.top, Space.l)
                    }
                    ForEach(found.rows, id: \.self) { row in
                        if let result = found.result(of: row) { rowView(row, result) }
                    }
                }
                .padding(.bottom, Space.dock)
                .column()
            }
            .onChange(of: search.selected) { _, row in if let row { proxy.scrollTo(row) } }
            .onChange(of: found.query) { if let first = found.rows.first { proxy.scrollTo(first, anchor: .top) } }
            .onAppear { if let row = search.selected { proxy.scrollTo(row, anchor: .center) } }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("見つかった会議")
    }

    private func rowView(_ row: MeetingSearch.Row, _ result: SearchResult) -> some View {
        let isSelected = search.selected == row
        return MeetingRow(isSelected: isSelected, isFocused: false, padding: Space.s) {
            switch row {
            case .meeting: heading(result.meeting)
            case .line(_, let line): said(result.meeting.lines[line])
            case .more: indented("") { Text("ほか \(result.hits.count - MeetingSearch.shownLines) 件").type(.body).foregroundStyle(Theme.faintInk) }
            }
        } onClick: {
            search.go(to: row, in: $selection)
        }
        .padding(.top, isMeeting(row) ? Space.l : 0)
        .id(row)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken(row, result))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { search.go(to: row, in: $selection) }
    }

    private func isMeeting(_ row: MeetingSearch.Row) -> Bool { if case .meeting = row { true } else { false } }

    private func heading(_ meeting: SearchableMeeting) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.l) {
            VStack(alignment: .leading, spacing: 3) {
                marked(meeting.title ?? "題名のない会議", rest: meeting.title == nil ? Theme.secondaryInk : Theme.ink)
                    .type(.reading, strong: meeting.title != nil).lineLimit(1)
                if !meeting.participants.isEmpty {
                    marked(meeting.participants.joined(separator: "、"), lead: 24).type(.body).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Text(date(meeting)).type(.caption, digits: true).foregroundStyle(Theme.faintInk).fixedSize()
        }
    }

    private func said(_ line: SearchableMeeting.Line) -> some View {
        indented(clock(line.start)) {
            (Text(line.speaker + "　").foregroundStyle(Theme.faintInk) + marked(line.text, lead: 16)).type(.body).lineLimit(2)
        }
    }

    private func indented(_ time: String, @ViewBuilder _ content: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(time).type(.body, digits: true).foregroundStyle(Theme.faintInk)
                .frame(width: TextRole.body.size(textSize) * 4.4, alignment: .leading)
            content()
        }
    }

    /// What was looked for stands out in ink, with a line under it.
    private func marked(_ text: String, lead: Int? = nil, rest: Color = Theme.secondaryInk) -> Text {
        found.query.pieces(of: text, lead: lead).reduce(Text("")) { all, piece in
            all + (piece.isMatch ? Text(piece.text).bold().underline().foregroundStyle(Theme.ink) : Text(piece.text).foregroundStyle(rest))
        }
    }

    private func date(_ meeting: SearchableMeeting) -> String {
        let day = DayHeading(meeting.startedAt, today: previewToday ?? Date()).title
        return "\(day) \(meetingTime(meeting.startedAt))"
    }

    private func spoken(_ row: MeetingSearch.Row, _ result: SearchResult) -> String {
        let meeting = result.meeting
        switch row {
        case .meeting: return ([meeting.title ?? "題名のない会議", date(meeting)] + meeting.participants).joined(separator: "、")
        case .line(_, let line):
            let line = meeting.lines[line]
            return "\(line.speaker)、\(clock(line.start))、" + found.query.pieces(of: line.text, lead: 16).map(\.text).joined()
        case .more: return "ほか \(result.hits.count - MeetingSearch.shownLines) 件を見る"
        }
    }
}
