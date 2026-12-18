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

    // Text, by opacity.
    static let ink = alpha(light: 0x000000, dark: 0xFFFFFF, 0.88)
    static let secondaryInk = alpha(light: 0x000000, dark: 0xFFFFFF, 0.6)
    static let faintInk = alpha(light: 0x000000, dark: 0xFFFFFF, 0.4)

    /// The accent is monochrome: near black in light mode, near white in dark mode.
    static let accent = dynamic(light: 0x18181B, dark: 0xEDEDEF)
    static let onAccent = dynamic(light: 0xFFFFFF, dark: 0x111113)
    /// The 録音 button: black in both modes, a step darker than the canvas in dark mode.
    static let primary = dynamic(light: 0x0B0B0C, dark: 0x000000)
    /// Their speech bubbles.
    static let bubble = dynamic(light: 0xE8E8EB, dark: 0x26262B)

    /// The recording dot, glowing. The only hue on screen.
    static let record = Color(nsColor: NSColor(srgbRed: 1, green: 0.16, blue: 0.22, alpha: 1))

    /// 録音開始, the one raised button: a faint top-to-bottom gradient of black in both modes.
    static let raisedTop = dynamic(light: 0x2A2A2F, dark: 0x2A2A2F)
    static let raisedBottom = dynamic(light: 0x141417, dark: 0x141417)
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

/// Four type sizes, two weights.
enum Typography {
    static let caption = Font.system(size: 11)
    static let captionStrong = Font.system(size: 11, weight: .semibold)
    static let captionMono = Font.system(size: 11).monospacedDigit()
    static let body = Font.system(size: 13)
    static let bodyStrong = Font.system(size: 13, weight: .semibold)
    static let bodyMono = Font.system(size: 13).monospacedDigit()
    static let reading = Font.system(size: 15)
    static let title = Font.system(size: 20, weight: .semibold)
    /// Button labels: one step up from body, semibold.
    static let button = Font.system(size: 15, weight: .semibold)
    static let buttonMono = Font.system(size: 15, weight: .semibold).monospacedDigit()
    static let buttonIcon = Font.system(size: 13, weight: .semibold)
    /// SF Symbols, one size everywhere.
    static let icon = Font.system(size: 12, weight: .regular)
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

/// Heights shared by rows and controls.
enum Size {
    static let row: CGFloat = 28
    /// Text fields and menu pickers.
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
}

/// Buttons as surfaces of different depth.
struct SurfaceButtonStyle: ButtonStyle {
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
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: Radius.pill, style: .circular)
        return configuration.label
            .font(kind == .plain ? Typography.bodyStrong : Typography.button)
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

/// The screen's call to action, 録音開始, lifted off the surface: a faint gradient, a light
/// edge along the top, and a soft shadow. Hover lifts it a little more; a press sinks it.
/// Every other button stays flat.
struct RaisedButtonStyle: ButtonStyle {
    /// Draws the hover state without a pointer, for previews.
    var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        Raised(configuration: configuration, forcedHover: hovering)
    }

    private struct Raised: View {
        let configuration: Configuration
        let forcedHover: Bool
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            let pressed = configuration.isPressed
            let lifted = (hovering || forcedHover) && !pressed
            let shape = RoundedRectangle(cornerRadius: Radius.pill, style: .circular)
            configuration.label
                .font(Typography.button)
                .padding(.horizontal, Space.button)
                .frame(minHeight: Size.button)
                .foregroundStyle(Theme.onStrong)
                .background(shape.fill(LinearGradient(colors: [Theme.raisedTop, Theme.raisedBottom],
                                                      startPoint: .top, endPoint: .bottom)))
                .overlay(shape.strokeBorder(Color.white.opacity(0.08)))
                // Light falling from above: a brighter edge along the top that fades by the middle.
                .overlay(shape.strokeBorder(LinearGradient(colors: [Color.white.opacity(0.14), .clear],
                                                           startPoint: .top, endPoint: .center)))
                .shadow(color: Theme.raisedShadow, radius: pressed ? 5 : lifted ? 12 : 10, y: pressed ? 3 : lifted ? 9 : 7)
                .shadow(color: Theme.record.opacity(lifted ? 0.16 : 0.1), radius: 14, y: 4)
                .offset(y: lifted ? -1.5 : 0)
                .scaleEffect(pressed ? 0.98 : 1)
                .animation(.easeOut(duration: 0.15), value: lifted)
                .animation(.easeOut(duration: 0.15), value: pressed)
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
    }
}

struct ProgressLine: View {
    let done: Int
    let total: Int

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.hairline)
                Capsule().fill(Theme.accent).frame(width: geometry.size.width * Double(done) / Double(max(total, 1)))
            }
        }
        .frame(height: 2)
    }
}

/// A small heading: caption size, spaced out, faint.
struct Eyebrow: View {
    let text: String
    var color: Color = Theme.faintInk

    var body: some View {
        Text(text).font(Typography.captionStrong).tracking(1).foregroundStyle(color)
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
