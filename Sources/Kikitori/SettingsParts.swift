import AppKit
import SwiftUI

/// What has the keyboard in the settings, apart from the text fields.
enum SettingsFocus: Hashable {
    case sidebar, back
    /// The row that opens a page.
    case row(SettingsPage)
}

/// The title of a page, with the way back over it.
struct SettingsTitle<Trailing: View>: View {
    let page: SettingsPage
    let focus: FocusState<SettingsFocus?>.Binding
    let back: () -> Void
    @ViewBuilder let trailing: Trailing

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            if let parent = page.parent {
                Button(action: back) {
                    HStack(spacing: Space.xs) {
                        Image(systemName: "chevron.left").type(.icon)
                        Text(parent.name)
                    }
                }
                .buttonStyle(SurfaceButtonStyle(kind: .plain))
                .focused(focus, equals: .back)
                .keyboardShortcut("[", modifiers: .command)
                .help("\(parent.name)に戻る（⌘[）").accessibilityLabel("\(parent.name)に戻る")
            }
            HStack(spacing: Space.l) {
                Text(page.name).type(.title).foregroundStyle(Theme.ink).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                trailing
            }
        }
    }
}

/// One setting under the other, with a line between them.
struct SettingsRows<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group(subviews: content) { rows in
                ForEach(rows) { row in
                    if row.id != rows.first?.id { Rectangle().fill(Theme.hairline).frame(height: 1) }
                    row.padding(.vertical, Space.s).frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                }
            }
        }
    }
}

/// The name of a setting, and under it what the user has to know to decide.
struct SettingsLabel: View {
    let title: String
    var note: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).type(.body).foregroundStyle(Theme.ink)
            if let note { SettingsNote(note) }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct SettingsNote: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).type(.caption, digits: true).foregroundStyle(Theme.faintInk).fixedSize(horizontal: false, vertical: true)
    }
}

/// What is wrong with one thing on a page.
struct SettingsWarning: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle")
            .type(.caption).foregroundStyle(Theme.secondaryInk).fixedSize(horizontal: false, vertical: true)
    }
}

/// The name on the left, and the value or a control on the right.
struct SettingsRow<Value: View>: View {
    let title: String
    var note: String?
    @ViewBuilder let value: Value

    var body: some View {
        HStack(spacing: Space.l) {
            SettingsLabel(title: title, note: note)
            Spacer(minLength: 0)
            value
        }
    }
}

struct SettingsToggle: View {
    let title: String
    var note: String?
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) { SettingsLabel(title: title, note: note) }.toggleStyle(SwitchStyle())
    }
}

/// A row that opens a page, with what is set there.
struct SettingsPageRow: View {
    let page: SettingsPage
    var note: String?
    let value: String
    let focus: FocusState<SettingsFocus?>.Binding
    let open: (SettingsPage) -> Void

    var body: some View {
        Button { open(page) } label: {
            HStack(spacing: Space.l) {
                SettingsLabel(title: page.name, note: note)
                Spacer(minLength: 0)
                HStack(spacing: Space.s) {
                    Text(value).type(.body, digits: true).foregroundStyle(Theme.secondaryInk).lineLimit(1)
                    Image(systemName: "chevron.right").type(.icon).foregroundStyle(Theme.faintInk).accessibilityHidden(true)
                }
                .fixedSize()
            }
        }
        .buttonStyle(Press())
        .focused(focus, equals: .row(page))
    }

    private struct Press: PrimitiveButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            KeyboardButton(configuration: configuration, face: Face(), radius: Radius.field, ringInset: -Space.xs)
        }
    }

    private struct Face: ButtonStyle {
        @State private var hovering = false

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .frame(minHeight: Size.control)
                .background(RoundedRectangle(cornerRadius: Radius.row, style: .continuous).fill(hovering ? Theme.hover : .clear).padding(.horizontal, -Space.m))
                .contentShape(Rectangle())
                .opacity(configuration.isPressed ? 0.75 : 1)
                .onHover { hovering = $0 }
        }
    }
}

/// Stands at the top of a page while something on it does not work.
struct SettingsProblemBanner: View {
    let problem: SettingsProblem
    let fix: (SettingsProblem.Fix) -> Void

    var body: some View {
        HStack(spacing: Space.l) {
            Image(systemName: "exclamationmark.triangle").type(.icon).foregroundStyle(Theme.ink).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(problem.title).type(.body, strong: true).foregroundStyle(Theme.ink)
                if !problem.text.isEmpty { Text(problem.text).type(.caption).foregroundStyle(Theme.secondaryInk) }
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            if let action = problem.fix {
                Button(action.label) { fix(action) }.buttonStyle(SurfaceButtonStyle(kind: .strong))
            }
        }
        .padding(.horizontal, Space.l).padding(.vertical, Space.m)
        .background(RoundedRectangle(cornerRadius: Radius.row, style: .continuous).fill(Theme.fill))
    }
}

/// A few options side by side; the row lines up with the others by its last name, not its chip.
struct SettingsChips<Choice: Identifiable & Equatable>: View {
    let title: String
    let choices: [Choice]
    let chosen: Choice
    let name: KeyPath<Choice, String>
    let choose: (Choice) -> Void

    var body: some View {
        HStack(spacing: Space.xs) {
            ForEach(choices) { choice in
                Button(choice[keyPath: name]) { choose(choice) }
                    .buttonStyle(ChipStyle(isChosen: choice == chosen))
                    .accessibilityLabel("\(title)、\(choice[keyPath: name])")
                    .accessibilityAddTraits(choice == chosen ? .isSelected : [])
            }
        }
        .fixedSize()
    }
}

/// The chosen one of several options, which opens the menu with all of them. A `Menu` would be out of
/// reach of Tab while the keyboard navigation of macOS is off.
struct SettingsMenu<Choice: Identifiable & Equatable>: View {
    let title: String
    let choices: [Choice]
    let chosen: Choice
    let name: KeyPath<Choice, String>
    let choose: (Choice) -> Void
    @State private var anchor = NSView()

    var body: some View {
        Button(action: open) {
            HStack(spacing: Space.s) {
                Text(chosen[keyPath: name])
                Image(systemName: "chevron.up.chevron.down").type(.caption).foregroundStyle(Theme.faintInk)
            }
        }
        .buttonStyle(SurfaceButtonStyle())
        .background(Anchor(view: anchor))
        .accessibilityLabel(title)
        .accessibilityValue(chosen[keyPath: name])
        .accessibilityHint("選ぶとメニューが開きます")
    }

    private func open() {
        let menu = NSMenu()
        for choice in choices {
            let item = MenuItem(title: choice[keyPath: name]) { choose(choice) }
            item.state = choice == chosen ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: menu.items.first { $0.state == .on }, at: NSPoint(x: 0, y: anchor.isFlipped ? 0 : anchor.bounds.height), in: anchor)
    }

    private struct Anchor: NSViewRepresentable {
        let view: NSView
        func makeNSView(context: Context) -> NSView { view }
        func updateNSView(_ view: NSView, context: Context) {}
    }

    private final class MenuItem: NSMenuItem {
        private let pick: () -> Void

        init(title: String, pick: @escaping () -> Void) {
            self.pick = pick
            super.init(title: title, action: #selector(run), keyEquivalent: "")
            target = self
        }

        @available(*, unavailable) required init(coder: NSCoder) { fatalError() }

        @objc private func run() { pick() }
    }
}
