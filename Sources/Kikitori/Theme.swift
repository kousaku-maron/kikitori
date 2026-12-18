import AppKit
import SwiftUI

/// Design tokens: every color, type size, spacing, and corner radius the app draws with.
/// The screen shows only surface grays, text grays, one accent, and the recording red.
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

    /// The recording dot and the one warning tone. The only red on screen.
    static let record = dynamic(light: 0xD8474C, dark: 0xE5484D)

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

/// The single accent color. Set it once at the root with `.accent(_:)`; views read it from
/// the environment, or as `.tint`. The candidates are here for comparing; keep the one the
/// owner picks.
enum Accent: String, CaseIterable {
    /// No hue: black in light mode, white in dark mode.
    case mono
    case teal
    case amber

    static let `default` = Accent.mono

    var color: Color {
        switch self {
        case .mono: Theme.dynamic(light: 0x18181B, dark: 0xEDEDEF)
        case .teal: Theme.dynamic(light: 0x2F7A70, dark: 0x4E9A8F)
        case .amber: Theme.dynamic(light: 0xA4672A, dark: 0xC9925A)
        }
    }

    /// Text and icons on an accent fill.
    var onColor: Color {
        switch self {
        case .mono: Theme.dynamic(light: 0xFFFFFF, dark: 0x111113)
        case .teal: Theme.dynamic(light: 0xFFFFFF, dark: 0x0E1513)
        case .amber: Theme.dynamic(light: 0xFFFFFF, dark: 0x17110A)
        }
    }
}

private struct AccentKey: EnvironmentKey {
    static let defaultValue = Accent.default
}

extension EnvironmentValues {
    var accent: Accent {
        get { self[AccentKey.self] }
        set { self[AccentKey.self] = newValue }
    }
}

extension View {
    func accent(_ accent: Accent) -> some View {
        environment(\.accent, accent).tint(accent.color)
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
}

enum Radius {
    static let control: CGFloat = 8
    static let card: CGFloat = 12
}

/// Heights shared by rows and controls.
enum Size {
    static let row: CGFloat = 28
    static let control: CGFloat = 28
}

/// Names and colors of the people in a transcript, in one place. The colors are muted and
/// share one lightness, so no speaker stands out and none reads as a second accent. Today
/// there are two speakers; when speakers get names, give each the next entry in order of
/// appearance.
enum SpeakerStyle {
    static let palette: [Color] = [
        Theme.dynamic(light: 0x4F6F8C, dark: 0x8FA9C0),  // slate blue
        Theme.dynamic(light: 0x5B7A5E, dark: 0x9AB79C),  // sage
        Theme.dynamic(light: 0x8A6E45, dark: 0xC4A983),  // sand
        Theme.dynamic(light: 0x8C5E55, dark: 0xC69C93),  // clay
        Theme.dynamic(light: 0x4E7C7A, dark: 0x8EBAB7),  // sea
        Theme.dynamic(light: 0x6E6F4E, dark: 0xAEAF8C),  // olive
    ]

    static func name(_ speaker: Speaker) -> String {
        switch speaker {
        case .me: "自分"
        case .other: "相手"
        }
    }

    static func color(_ speaker: Speaker) -> Color {
        switch speaker {
        case .me: palette[0]
        case .other: palette[1]
        }
    }
}

/// Buttons as surfaces of different depth. Only 録音を始める uses the accent.
struct SurfaceButtonStyle: ButtonStyle {
    enum Kind {
        case accent
        /// The main action of a screen.
        case strong
        case subtle
        case outline
        /// Text only, for small actions in a row or a banner.
        case plain
    }

    var kind: Kind = .subtle
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accent) private var accent

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
        return configuration.label
            .font(Typography.bodyStrong)
            .padding(.horizontal, kind == .plain ? 0 : Space.m)
            .frame(minHeight: Size.control)
            .foregroundStyle(foreground)
            .background(shape.fill(fill))
            .overlay(shape.strokeBorder(kind == .subtle || kind == .outline ? Theme.hairline : .clear))
            .brightness(configuration.isPressed ? -0.05 : 0)
            .opacity(isEnabled ? 1 : 0.5)
            .contentShape(shape)
    }

    private var foreground: Color {
        switch kind {
        case .accent: accent.onColor
        case .strong: Theme.onStrong
        case .subtle, .outline: Theme.ink
        case .plain: Theme.secondaryInk
        }
    }

    private var fill: Color {
        switch kind {
        case .accent: accent.color
        case .strong: Theme.strong
        case .subtle: Theme.control
        case .outline, .plain: .clear
        }
    }
}

/// A thin progress line in the accent color.
struct ProgressLine: View {
    let done: Int
    let total: Int

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.hairline)
                Capsule().fill(.tint).frame(width: geometry.size.width * Double(done) / Double(max(total, 1)))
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
