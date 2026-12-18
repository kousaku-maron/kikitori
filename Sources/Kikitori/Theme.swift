import AppKit
import SwiftUI

/// Design tokens: every color, spacing, and corner radius the app draws with.
/// Surfaces step up in lightness instead of casting shadows; text uses opacity for hierarchy.
enum Theme {
    // Surfaces, from the bottom layer up.
    static let canvas = dynamic(light: 0xEFEFF1, dark: 0x0E0E10)
    static let surface = dynamic(light: 0xFAFAFA, dark: 0x151518)
    static let control = dynamic(light: 0xEDEDF0, dark: 0x1C1C20)
    static let selected = dynamic(light: 0xE4E4E8, dark: 0x24242A)
    /// The strongest button: near black in light mode, the brightest surface in dark mode.
    static let strong = dynamic(light: 0x18181B, dark: 0x2C2C33)
    static let onStrong = text(light: 0xFFFFFF, dark: 0xFFFFFF, alpha: 0.92)

    static let hairline = text(light: 0x000000, dark: 0xFFFFFF, alpha: 0.08)

    // Text, by opacity.
    static let ink = text(light: 0x000000, dark: 0xFFFFFF, alpha: 0.88)
    static let secondaryInk = text(light: 0x000000, dark: 0xFFFFFF, alpha: 0.6)
    static let faintInk = text(light: 0x000000, dark: 0xFFFFFF, alpha: 0.4)

    /// The recording dot. The one place red is used.
    static let record = dynamic(light: 0xE5484D, dark: 0xE5484D)
    static let warning = dynamic(light: 0x9A6A1F, dark: 0xD4A65E)
    static let error = dynamic(light: 0xB8404A, dark: 0xE0848B)

    static func dynamic(light: UInt32, dark: UInt32) -> Color {
        text(light: light, dark: dark, alpha: 1)
    }

    private static func text(light: UInt32, dark: UInt32, alpha: CGFloat) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light, alpha: alpha)
        })
    }
}

/// The single accent color, applied with `.tint` at the root and read as `.tint`.
/// The candidates are here for comparing; keep the one the owner picks.
enum Accent: CaseIterable {
    case indigo, violet, teal

    static let `default` = Accent.indigo

    var color: Color {
        switch self {
        case .indigo: Theme.dynamic(light: 0x4F55C8, dark: 0x676CC4)
        case .violet: Theme.dynamic(light: 0x7652C6, dark: 0x8269C2)
        case .teal: Theme.dynamic(light: 0x23807A, dark: 0x3A8F87)
        }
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
}

enum Radius {
    static let control: CGFloat = 8
    static let card: CGFloat = 12
}

/// Names and colors of the people in a transcript, in one place. The palette's colors share
/// one lightness so no speaker stands out. Today there are two speakers; when speakers get
/// names, give each the next palette entry in order of appearance.
enum SpeakerStyle {
    static let palette: [Color] = [
        Theme.dynamic(light: 0x5B63C2, dark: 0x9EA4E6),  // periwinkle
        Theme.dynamic(light: 0x3D8468, dark: 0x82C2A6),  // sage
        Theme.dynamic(light: 0x9C6B2C, dark: 0xD6AE76),  // amber
        Theme.dynamic(light: 0xA8546B, dark: 0xDE9AA8),  // rose
        Theme.dynamic(light: 0x3A7B9C, dark: 0x82B8D3),  // sky
        Theme.dynamic(light: 0x6F7536, dark: 0xB7BB7E),  // olive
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
    }

    var kind: Kind = .subtle
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
        return configuration.label
            .font(.system(size: 13, weight: .medium))
            .padding(.horizontal, Space.m).padding(.vertical, 6)
            .foregroundStyle(foreground)
            .background(shape.fill(fill))
            .overlay(shape.strokeBorder(kind == .accent || kind == .strong ? Color.clear : Theme.hairline))
            .brightness(configuration.isPressed ? -0.04 : 0)
            .opacity(isEnabled ? 1 : 0.7)
            .contentShape(shape)
    }

    private var foreground: AnyShapeStyle {
        switch kind {
        case .accent, .strong: AnyShapeStyle(Theme.onStrong)
        case .subtle, .outline: AnyShapeStyle(Theme.ink)
        }
    }

    private var fill: AnyShapeStyle {
        switch kind {
        case .accent: AnyShapeStyle(.tint)
        case .strong: AnyShapeStyle(Theme.strong)
        case .subtle: AnyShapeStyle(Theme.control)
        case .outline: AnyShapeStyle(Color.clear)
        }
    }
}

/// A small label, as used for section headings and speaker names.
struct Eyebrow: View {
    let text: String
    var color: Color = Theme.faintInk

    var body: some View {
        Text(text).font(.system(size: 11, weight: .semibold)).tracking(0.8).foregroundStyle(color)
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
