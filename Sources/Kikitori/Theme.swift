import AppKit
import SwiftUI

/// Every color the app draws with, each with a light and a dark value.
enum Theme {
    static let canvas = dynamic(light: 0xF6F7FB, dark: 0x101116)
    static let card = dynamic(light: 0xFFFFFF, dark: 0x191A21)
    static let sidebar = dynamic(light: 0xEEF0F6, dark: 0x15161C)
    static let ink = dynamic(light: 0x16171D, dark: 0xF2F3F7)
    static let secondaryInk = dynamic(light: 0x6B6F7E, dark: 0x9A9EAD)
    static let faintInk = dynamic(light: 0xA3A7B5, dark: 0x5F6372)
    static let hairline = dynamic(light: 0xE3E5EE, dark: 0x2A2C36)
    static let selection = dynamic(light: 0xE3E6FA, dark: 0x262A45)
    /// The black pill (white in dark mode, so it still stands out).
    static let pill = dynamic(light: 0x111216, dark: 0xF2F3F7)
    static let pillInk = dynamic(light: 0xFFFFFF, dark: 0x111216)
    static let accent = dynamic(light: 0x6D5DF5, dark: 0x9A8CFF)
    static let record = Color(hex: 0xF0384B)
    static let warning = dynamic(light: 0xB55A00, dark: 0xF5A04A)
    static let error = dynamic(light: 0xC62A3A, dark: 0xFF6B78)

    /// The card's edge, pale violet to blue to cyan.
    static var border: LinearGradient {
        LinearGradient(colors: [Color(hex: 0x8B6CF6).opacity(0.45), Color(hex: 0x4F7BF7).opacity(0.25),
                                Color(hex: 0x5ED3F3).opacity(0.45)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light)
        })
    }
}

/// Names and colors of the people in a transcript, in one place. Today there are two
/// speakers. When speakers get names, give each a palette index in order of appearance.
enum SpeakerStyle {
    static let palette: [Color] = [
        Color(hex: 0x6D5DF5),  // violet
        Color(hex: 0x14A37F),  // green
        Color(hex: 0xE0663B),  // orange
        Color(hex: 0x2F8FE0),  // blue
        Color(hex: 0xD14D9A),  // pink
        Color(hex: 0xB28B12),  // ochre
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

/// The black, fully rounded button.
struct PillButtonStyle: ButtonStyle {
    var prominent = true

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .padding(.horizontal, 16).padding(.vertical, 8)
            .foregroundStyle(prominent ? Theme.pillInk : Theme.ink)
            .background {
                // A capsule's stroke leaves a stray vertical line beside it when drawn offscreen.
                let shape = RoundedRectangle(cornerRadius: 100, style: .circular)
                shape.fill(prominent ? Theme.pill : Theme.card)
                    .overlay(shape.strokeBorder(prominent ? Color.clear : Theme.hairline))
            }
            .opacity(configuration.isPressed ? 0.75 : 1)
            .contentShape(RoundedRectangle(cornerRadius: 100, style: .circular))
    }
}

/// A small all-caps label, as used for section headings and speaker names.
struct Eyebrow: View {
    let text: String
    var color: Color = Theme.secondaryInk

    var body: some View {
        Text(text).font(.system(size: 10.5, weight: .semibold)).tracking(1.2).foregroundStyle(color)
    }
}

extension View {
    /// Sets the view on a white rounded card with a pale gradient edge, on the window's canvas.
    func card() -> some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        return background(Theme.card)
            .clipShape(shape)
            .overlay(shape.strokeBorder(Theme.border, lineWidth: 1))
            .shadow(color: .black.opacity(0.05), radius: 14, y: 4)
            .padding(10)
            .background(Theme.canvas)
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(nsColor: NSColor(hex: hex))
    }
}

private extension NSColor {
    convenience init(hex: UInt32) {
        self.init(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}
