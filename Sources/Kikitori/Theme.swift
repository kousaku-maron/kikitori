import AppKit
import SwiftUI

/// Design tokens: every color, type size, spacing, and corner radius the app draws with.
/// The screen shows only black, grays, and white, plus the vivid recording red.
/// Surfaces step up in lightness instead of casting shadows; text uses opacity for hierarchy.
enum Theme {
    // Surfaces, from the bottom layer up.
    static let canvas = dynamic(light: 0xEFEFF1, dark: 0x0E0E10)
    static let surface = dynamic(light: 0xFAFAFA, dark: 0x151518)
    static let control = dynamic(light: 0xEDEDF0, dark: 0x1C1C20)
    static let selected = dynamic(light: 0xE4E4E8, dark: 0x24242A)
    /// The strongest button: near black in light mode, the brightest surface in dark mode.
    static let strong = dynamic(light: 0x18181B, dark: 0x2C2C33)
    static let onStrong = alpha(light: 0xFFFFFF, dark: 0xFFFFFF, 0.92)

    static let hairline = alpha(light: 0x000000, dark: 0xFFFFFF, 0.08)

    // Text, by opacity. Every step reads at 4.5:1 or better on every surface (ContrastTests).
    static let ink = alpha(light: 0x000000, dark: 0xFFFFFF, 0.92)
    static let secondaryInk = alpha(light: 0x000000, dark: 0xFFFFFF, 0.76)
    static let faintInk = alpha(light: 0x000000, dark: 0xFFFFFF, 0.62)

    /// The accent is monochrome: near black in light mode, near white in dark mode.
    static let accent = dynamic(light: 0x18181B, dark: 0xEDEDEF)
    static let onAccent = dynamic(light: 0xFFFFFF, dark: 0x111113)
    /// The 録音 button: black in both modes, a step darker than the canvas in dark mode.
    static let primary = dynamic(light: 0x0B0B0C, dark: 0x000000)
    /// Their speech bubbles.
    static let bubble = dynamic(light: 0xE8E8EB, dark: 0x26262B)

    /// The recording dot, glowing. The only hue on screen, and only for recording: errors and
    /// missing settings use words and a symbol instead.
    static let record = Color(nsColor: NSColor(srgbRed: 1, green: 0.16, blue: 0.22, alpha: 1))

    /// The soft shadow under the raised button; lighter on the light canvas.
    static let raisedShadow = Color(nsColor: NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return NSColor(white: 0, alpha: isDark ? 0.5 : 0.3)
    })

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
    static let xxxl: CGFloat = 48
    /// Left and right padding inside a button.
    static let button: CGFloat = 20
    static let barButton: CGFloat = 16
}

/// Corner radii. A shape set inside another, with padding between, uses `inset(_:by:)` so
/// both corners share one center.
enum Radius {
    /// Buttons and chips: larger than half of any control's height, so they draw as capsules.
    /// (Much larger values leave stray lines at the ends of a stroked edge.)
    static let pill: CGFloat = 100
    /// Sidebar rows.
    static let row: CGFloat = 10
    /// Menus that float over the content.
    static let menu: CGFloat = 12
    /// Cards and large surfaces, such as the detail pane.
    static let card: CGFloat = 18
    static let bubble: CGFloat = 20

    static func inset(_ outer: CGFloat, by padding: CGFloat) -> CGFloat { max(outer - padding, 0) }
}

/// Least heights shared by rows and controls; larger text makes them grow.
enum Size {
    static let row: CGFloat = 28
    /// Text fields, menu pickers, and text-only buttons.
    static let control: CGFloat = 28
    static let button: CGFloat = 42
    /// Buttons and level chips in the recording bar.
    static let barButton: CGFloat = 38
    /// The red dot and the stop square inside a button.
    static let buttonMark: CGFloat = 10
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

/// Buttons as surfaces of different depth.
struct SurfaceButtonStyle: PrimitiveButtonStyle {
    enum Kind {
        /// 停止: black with white text, with a hairline edge so it reads in dark mode.
        case primary
        /// The main action of a screen.
        case strong
        case subtle
        case outline
        /// Text only, for small actions in a row or a banner.
        case plain
    }

    /// `bar` is the slightly lower button in the recording bar.
    enum Scale { case regular, bar }

    var kind: Kind = .subtle
    var scale: Scale = .regular

    func makeBody(configuration: Configuration) -> some View {
        KeyboardButton(configuration: configuration, face: SurfaceButtonFace(kind: kind, scale: scale),
                       radius: kind == .plain ? Radius.row : Radius.pill, ringInset: kind == .plain ? -Space.xs : 0)
    }
}

private struct SurfaceButtonFace: ButtonStyle {
    let kind: SurfaceButtonStyle.Kind
    let scale: SurfaceButtonStyle.Scale
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: Radius.pill, style: .circular)
        return configuration.label
            .type(kind == .plain ? .body : .button, strong: true)
            .padding(.horizontal, kind == .plain ? 0 : scale == .bar ? Space.barButton : Space.button)
            .frame(minHeight: kind == .plain ? Size.control : scale == .bar ? Size.barButton : Size.button)
            .foregroundStyle(foreground)
            .background(shape.fill(fill))
            .overlay(shape.strokeBorder(kind == .strong || kind == .plain ? .clear : Theme.hairline))
            .brightness(configuration.isPressed ? -0.05 : 0)
            .opacity(isEnabled ? 1 : 0.5)
            .contentShape(shape)
    }

    private var foreground: Color {
        switch kind {
        case .primary, .strong: Theme.onStrong
        case .subtle, .outline: Theme.ink
        case .plain: Theme.secondaryInk
        }
    }

    private var fill: Color {
        switch kind {
        case .primary: Theme.primary
        case .strong: Theme.strong
        case .subtle: Theme.control
        case .outline, .plain: .clear
        }
    }
}

/// The screen's call to action, 録音開始. Its face is one flat black; it floats only through
/// what lies outside the face: a thin light edge, a soft shadow with a trace of red, and a
/// small lift on hover. A press sinks it. Every other button sits flat. With reduced motion
/// on, it stays still.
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
        var shadowRadius: CGFloat = 10
        var shadowDrop: CGFloat = 7
        var glow = 0.1

        init(hovering: Bool, pressed: Bool, reduceMotion: Bool) {
            if reduceMotion { return }
            if pressed {
                (scale, shadowRadius, shadowDrop) = (0.98, 5, 3)
            } else if hovering {
                (lift, shadowRadius, shadowDrop, glow) = (1.5, 12, 9, 0.16)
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
            let shape = RoundedRectangle(cornerRadius: Radius.pill, style: .circular)
            configuration.label
                .type(.button, strong: true)
                .padding(.horizontal, Space.button)
                .frame(minHeight: Size.button)
                .foregroundStyle(Theme.onStrong)
                .background(shape.fill(Theme.primary))
                .overlay(shape.strokeBorder(Color.white.opacity(0.08)))
                .shadow(color: Theme.raisedShadow, radius: pose.shadowRadius, y: pose.shadowDrop)
                .shadow(color: Theme.record.opacity(pose.glow), radius: 14, y: 4)
                .brightness(reduceMotion && configuration.isPressed ? 0.08 : 0)
                .offset(y: -pose.lift)
                .scaleEffect(pose.scale)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: pose)
                .opacity(isEnabled ? 1 : 0.5)
                .contentShape(shape)
                .onHover { hovering = $0 }
        }
    }
}

/// The red recording dot, lit up with a soft glow.
struct RecordingDot: View {
    var size: CGFloat = 8

    var body: some View {
        Circle().fill(Theme.record).frame(width: size, height: size)
            .shadow(color: Theme.record.opacity(0.9), radius: size * 0.4)
            .shadow(color: Theme.record.opacity(0.6), radius: size)
            .accessibilityHidden(true)
    }
}

struct ProgressLine: View {
    let done: Int
    let total: Int
    var label = "清書の進み"
    /// What VoiceOver reads, when the numbers are not counts.
    var value: String?

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.hairline)
                Capsule().fill(Theme.accent).frame(width: geometry.size.width * Double(done) / Double(max(total, 1)))
            }
        }
        .frame(height: 2)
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
    /// Sets the view on a surface card with a hairline edge, on the window's canvas.
    func card() -> some View {
        let shape = RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
        return background(Theme.surface)
            .clipShape(shape)
            .overlay(shape.strokeBorder(Theme.hairline))
            .padding(Space.s)
            .background(Theme.canvas)
    }
}

private extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat) {
        self.init(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}
