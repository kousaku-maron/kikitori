import AppKit
import SwiftUI

/// Design tokens: every color, spacing, and corner radius the app draws with. docs/design/system.md
/// says what each is for. One warm page, quiet fills on it, and the vivid recording red; only the
/// dock floats. Text steps down in color, not in weight.
enum Theme {
    /// The window, edge to edge.
    static let page = dynamic(light: 0xFBFAF6, dark: 0x1A1917)
    /// Under the pointer.
    static let hover = dynamic(light: 0xF5F3EC, dark: 0x22201E)
    /// Chosen rows, quiet buttons, fields, notices, and their speech bubbles.
    static let fill = dynamic(light: 0xEFEDE5, dark: 0x2B2926)

    // Text. Every step reads at 4.5:1 or better on every surface (ContrastTests).
    static let ink = dynamic(light: 0x1C1B18, dark: 0xF3F0E8)
    static let secondaryInk = dynamic(light: 0x57544C, dark: 0xBDB8AC)
    static let faintInk = dynamic(light: 0x6E6A60, dark: 0x9C9789)
    static let hairline = alpha(light: 0x000000, dark: 0xFFFFFF, 0.09)

    /// My bubbles, the main button of a page, and whatever is switched on.
    static let accent = ink
    static let onAccent = dynamic(light: 0xFFFFFF, dark: 0x1C1B18)

    /// The bar that floats at the bottom of the window, dark in both modes.
    static let dock = dynamic(light: 0x1C1B18, dark: 0x35322E)
    static let onDock = dynamic(light: 0xFFFFFF, dark: 0xFFFFFF)
    static let onDockFaint = dynamic(light: 0xB9B5AB, dark: 0xC4C0B6)
    /// The 停止 button, set into the dock.
    static let dockButton = onDock
    static let onDockButton = dynamic(light: 0x1C1B18, dark: 0x1C1B18)
    static let dockShadow = alpha(light: 0x000000, dark: 0x000000, 0.24)

    /// The only hue on screen, and only for recording: errors and missing settings use words and
    /// a symbol instead.
    static let record = Color(nsColor: NSColor(srgbRed: 1, green: 0.18, blue: 0.25, alpha: 1))

    static func dynamic(light: UInt32, dark: UInt32) -> Color {
        alpha(light: light, dark: dark, 1)
    }

    private static func alpha(light: UInt32, dark: UInt32, _ alpha: CGFloat) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light, alpha: alpha)
        })
    }
}

/// Spacing, in multiples of 4.
enum Space {
    static let xs: CGFloat = 4
    static let s: CGFloat = 8
    static let m: CGFloat = 12
    static let l: CGFloat = 16
    static let xl: CGFloat = 24
    static let xxl: CGFloat = 32
    /// What the dock covers at the bottom of a page, so that its last line can scroll clear.
    static let dock: CGFloat = 112
}

/// Corner radii. A shape set inside another, with padding between, uses `inset(_:by:)` so
/// both corners share one center.
enum Radius {
    /// Buttons and chips: larger than half of any control's height, so they draw as capsules.
    /// (Much larger values leave stray lines at the ends of a stroked edge.)
    static let pill: CGFloat = 100
    /// Rows, notices, and chosen models.
    static let row: CGFloat = 14
    static let field: CGFloat = 10
    static let bubble: CGFloat = 20

    static func inset(_ outer: CGFloat, by padding: CGFloat) -> CGFloat { max(outer - padding, 0) }
}

/// Least heights shared by controls, and the page's width; larger text makes them grow.
enum Size {
    static let control: CGFloat = 32
    static let dock: CGFloat = 48
    /// The button set into the dock.
    static let dockButton: CGFloat = 36
    /// The red dot and the stop square.
    static let mark: CGFloat = 10
    /// Every page is one column of this width, in the middle of the window.
    static let column: CGFloat = 680
}

/// How each speaker is named. The transcript puts 自分 on the right in the accent and
/// everyone else on the left in gray, so speakers need no colors of their own.
enum SpeakerStyle {
    static func name(_ speaker: Speaker) -> String {
        switch speaker {
        case .me: "自分"
        case .other: "相手"
        }
    }

    static func name(_ segment: TranscriptSegment) -> String { segment.name ?? name(segment.speaker) }
}

/// Every button but the ones in the dock. All are flat.
struct SurfaceButtonStyle: PrimitiveButtonStyle {
    enum Kind {
        /// The one thing to do next on a page.
        case strong
        case quiet
        /// `quiet` inside a filled area, where the fill itself would not show.
        case onFill
        /// Text only, for small actions beside others.
        case plain
    }

    var kind: Kind = .quiet

    func makeBody(configuration: Configuration) -> some View {
        KeyboardButton(configuration: configuration, face: SurfaceButtonFace(kind: kind),
                       radius: kind == .plain ? Radius.field : Radius.pill, ringInset: kind == .plain ? -Space.xs : 0)
    }
}

private struct SurfaceButtonFace: ButtonStyle {
    let kind: SurfaceButtonStyle.Kind
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: Radius.pill, style: .circular)
        return configuration.label
            .type(.body, strong: kind != .plain)
            .lineLimit(1).fixedSize()
            .padding(.horizontal, kind == .plain ? 0 : Space.l)
            .frame(minHeight: Size.control)
            .foregroundStyle(foreground)
            .background(shape.fill(background))
            .opacity(isEnabled ? configuration.isPressed ? 0.75 : 1 : 0.45)
            .contentShape(shape)
    }

    private var foreground: Color {
        switch kind {
        case .strong: Theme.onAccent
        case .quiet, .onFill: Theme.ink
        case .plain: Theme.secondaryInk
        }
    }

    private var background: Color {
        switch kind {
        case .strong: Theme.accent
        case .quiet: Theme.fill
        case .onFill: Theme.page
        case .plain: .clear
        }
    }
}

/// A switch that Tab reaches like every other control.
struct SwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: { configuration.label }
            .buttonStyle(Press(isOn: configuration.isOn))
            .accessibilityAddTraits(.isToggle)
            .accessibilityValue(configuration.isOn ? "オン" : "オフ")
    }

    private struct Press: PrimitiveButtonStyle {
        let isOn: Bool

        func makeBody(configuration: Configuration) -> some View {
            KeyboardButton(configuration: configuration, face: Face(isOn: isOn), radius: Radius.field, ringInset: -Space.xs)
        }
    }

    private struct Face: ButtonStyle {
        let isOn: Bool
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        func makeBody(configuration: Configuration) -> some View {
            HStack(spacing: Space.l) {
                configuration.label
                Spacer(minLength: 0)
                Capsule().fill(isOn ? Theme.accent : Theme.faintInk.opacity(0.45))
                    .frame(width: 38, height: 22)
                    .overlay(alignment: isOn ? .trailing : .leading) {
                        Circle().fill(isOn ? Theme.onAccent : .white).padding(3)
                    }
                    .animation(reduceMotion ? nil : Motion.quick, value: isOn)
            }
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(Rectangle())
        }
    }
}

/// How long things move. With reduced motion on, nothing does.
enum Motion {
    /// A control answering the pointer.
    static let quick = Animation.easeOut(duration: 0.15)
    /// One page giving way to another.
    static let page = Animation.easeInOut(duration: 0.2)
}

/// One of a few options in a row; the chosen one has a fill.
struct ChipStyle: PrimitiveButtonStyle {
    let isChosen: Bool

    func makeBody(configuration: Configuration) -> some View {
        KeyboardButton(configuration: configuration, face: Face(isChosen: isChosen), radius: Radius.pill)
    }

    private struct Face: ButtonStyle {
        let isChosen: Bool
        @State private var hovering = false

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .type(.body, strong: isChosen)
                .foregroundStyle(isChosen ? Theme.ink : Theme.secondaryInk)
                .padding(.horizontal, Space.m).frame(minHeight: 28)
                .background(Capsule().fill(isChosen ? Theme.fill : hovering ? Theme.hover : .clear))
                .contentShape(Capsule())
                .onHover { hovering = $0 }
        }
    }
}

/// The one thing that floats: a dark capsule at the bottom of the window. 録音開始 is all of it, and
/// the same place holds the time and 停止 while recording.
struct Dock<Content: View>: View {
    var pose = RaisedButtonStyle.Pose()
    @ViewBuilder let content: Content

    var body: some View {
        content
            .frame(minHeight: Size.dock)
            .background(Capsule().fill(Theme.dock).shadow(color: Theme.dockShadow, radius: pose.shadowRadius, y: pose.shadowDrop))
            .overlay(Capsule().strokeBorder(Theme.onDock.opacity(0.1), lineWidth: 0.5))
    }
}

/// 録音開始. It lifts a little on hover and sinks when pressed. With reduced motion on, it stays still.
struct RaisedButtonStyle: PrimitiveButtonStyle {
    /// Draws the hover state without a pointer, for previews.
    var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        KeyboardButton(configuration: configuration, face: Face(forcedHover: hovering), radius: Radius.pill)
    }

    /// Where the button sits for the pointer's state.
    struct Pose: Equatable {
        var lift: CGFloat = 0
        var scale: CGFloat = 1
        var shadowRadius: CGFloat = 16
        var shadowDrop: CGFloat = 8

        init() {}

        init(hovering: Bool, pressed: Bool, reduceMotion: Bool) {
            if reduceMotion { return }
            if pressed {
                (scale, shadowRadius, shadowDrop) = (0.98, 8, 4)
            } else if hovering {
                (lift, shadowRadius, shadowDrop) = (1.5, 20, 11)
            }
        }
    }

    private struct Face: ButtonStyle {
        let forcedHover: Bool

        func makeBody(configuration: Configuration) -> some View {
            Raised(configuration: configuration, forcedHover: forcedHover)
        }
    }

    private struct Raised: View {
        let configuration: ButtonStyleConfiguration
        let forcedHover: Bool
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            let pose = Pose(hovering: hovering || forcedHover, pressed: configuration.isPressed, reduceMotion: reduceMotion)
            Dock(pose: pose) { configuration.label.padding(.horizontal, Space.xl) }
                .brightness(reduceMotion && configuration.isPressed ? 0.08 : 0)
                .offset(y: -pose.lift)
                .scaleEffect(pose.scale)
                .animation(reduceMotion ? nil : Motion.quick, value: pose)
                .opacity(isEnabled ? 1 : 0.5)
                .contentShape(Capsule())
                .onHover { hovering = $0 }
        }
    }
}

struct RecordingDot: View {
    var body: some View {
        Circle().fill(Theme.record).frame(width: Size.mark, height: Size.mark).accessibilityHidden(true)
    }
}

/// The key that does what the button beside it does.
struct KeyHint: View {
    let key: String
    var color = Theme.faintInk

    var body: some View { Text(key).type(.caption).foregroundStyle(color).accessibilityHidden(true) }
}

struct ProgressLine: View {
    let done: Int
    let total: Int
    var label = "清書の進み"
    /// What VoiceOver reads, when the numbers are not counts.
    var value: String?
    var track = Theme.fill
    var color = Theme.accent

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(track)
                Capsule().fill(color).frame(width: geometry.size.width * Double(done) / Double(max(total, 1)))
            }
        }
        .frame(height: 3)
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue(value ?? "\(total) 件中 \(done) 件")
    }
}

/// A small heading: caption size, faint.
struct Eyebrow: View {
    let text: String
    var color: Color = Theme.faintInk

    var body: some View {
        Text(text).type(.caption, strong: true).foregroundStyle(color)
            .accessibilityAddTraits(.isHeader)
    }
}

extension View {
    /// Lays a page out as one column in the middle of the window, as wide as the text needs.
    func column(_ width: CGFloat = Size.column) -> some View { modifier(Column(width: width)) }

    /// Lets the bottom of a scrolling page fade out behind the dock.
    func dock(isShown: Bool = true, @ViewBuilder _ dock: () -> some View) -> some View {
        overlay(alignment: .bottom) {
            if isShown {
                LinearGradient(colors: [Theme.page.opacity(0), Theme.page], startPoint: .top, endPoint: .bottom)
                    .frame(height: Space.dock).allowsHitTesting(false)
            }
        }
        .overlay(alignment: .bottom) { if isShown { dock().padding(.bottom, Space.xl) } }
    }
}

private struct Column: ViewModifier {
    let width: CGFloat
    @Environment(\.textSize) private var textSize

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: width * max(TextRole.reading.size(textSize) / TextRole.reading.size(.medium), 1), alignment: .leading)
            .padding(.horizontal, Space.xxl)
            .frame(maxWidth: .infinity)
    }
}

/// Puts views side by side, and goes on to the next line when the width runs out.
struct Flow: Layout {
    var spacing: CGFloat = Space.s
    var lineSpacing: CGFloat = Space.xs

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let frames = frames(width: proposal.width ?? .infinity, subviews)
        return CGSize(width: frames.map(\.maxX).max() ?? 0, height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (frame, view) in zip(frames(width: bounds.width, subviews), subviews) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    private func frames(width: CGFloat, _ subviews: Subviews) -> [CGRect] {
        var lines: [[CGRect]] = [[]]
        for view in subviews {
            let ideal = view.sizeThatFits(.unspecified)
            let size = ideal.width > width ? view.sizeThatFits(ProposedViewSize(width: width, height: nil)) : ideal
            var x = lines[lines.count - 1].last.map { $0.maxX + spacing } ?? 0
            if x > 0, x + size.width > width { lines.append([]); x = 0 }
            lines[lines.count - 1].append(CGRect(origin: CGPoint(x: x, y: 0), size: size))
        }
        var y: CGFloat = 0
        return lines.flatMap { line in
            let height = line.map(\.height).max() ?? 0
            defer { y += height + lineSpacing }
            return line.map { $0.offsetBy(dx: 0, dy: y + (height - $0.height) / 2) }
        }
    }
}

private extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat) {
        self.init(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}
