import AppKit
import SwiftUI

/// The text size the user picks in the settings (or with ⌘+ and ⌘−).
enum TextSize: String, CaseIterable, Identifiable {
    case small, medium, large

    static let key = "textSize"
    var id: Self { self }

    var name: String {
        switch self {
        case .small: "小"
        case .medium: "中"
        case .large: "大"
        }
    }

    /// One step up or down, stopping at the ends.
    func stepped(by offset: Int) -> TextSize {
        let all = Self.allCases
        return all[min(max(all.firstIndex(of: self)! + offset, 0), all.count - 1)]
    }
}

/// What a piece of text is for. Each role has one size per `TextSize`: 12, 13, 15, and 28 at 中.
enum TextRole: CaseIterable {
    /// Times, counts, and small headings.
    case caption
    case body
    /// The transcript.
    case reading
    /// 録音開始, the time, and 停止, in the dock.
    case dock
    /// The title of a page or a meeting, and the only text in Mincho.
    case title
    /// SF Symbols.
    case icon

    func size(_ textSize: TextSize) -> CGFloat {
        let (small, medium, large): (CGFloat, CGFloat, CGFloat) = switch self {
        case .caption: (11, 12, 14)
        case .body: (12, 13, 16)
        case .reading: (13, 15, 19)
        case .dock: (14, 15, 18)
        case .title: (24, 28, 34)
        case .icon: (12, 13, 16)
        }
        return switch textSize {
        case .small: small
        case .medium: medium
        case .large: large
        }
    }

    /// New York for Latin letters and digits, and Hiragino Mincho for Japanese. Both come with macOS.
    private static func titleFont(size: CGFloat) -> NSFont {
        let system = NSFont.systemFont(ofSize: size, weight: .semibold)
        guard let serif = system.fontDescriptor.withDesign(.serif) else { return system }
        let mincho = NSFontDescriptor(fontAttributes: [.name: "HiraMinProN-W6"])
        return NSFont(descriptor: serif.addingAttributes([.cascadeList: [mincho]]), size: size) ?? system
    }

    func font(_ textSize: TextSize, strong: Bool) -> Font {
        self == .title ? Font(Self.titleFont(size: size(textSize)))
            : .system(size: size(textSize), weight: strong ? .semibold : .regular)
    }

    /// Titles close up a little; body text keeps the font's own spacing.
    func tracking(_ textSize: TextSize) -> CGFloat { self == .title ? -0.02 * size(textSize) : 0 }

    /// The gap to add between lines. Running text gets a line height of 1.6 to 1.7 times its
    /// size, which Japanese needs; SwiftUI's own is about 1.25. Titles stay tighter.
    func lineSpacing(_ textSize: TextSize) -> CGFloat {
        let size = size(textSize)
        let font = NSFont.systemFont(ofSize: size)
        let natural = font.ascender - font.descender + font.leading
        return max((size * (self == .title ? 1.35 : 1.62) - natural).rounded(.down), 0)
    }
}

extension EnvironmentValues {
    @Entry var textSize: TextSize = .medium
}

private struct TypeStyle: ViewModifier {
    let role: TextRole
    let strong: Bool
    let digits: Bool
    @Environment(\.textSize) private var textSize

    func body(content: Content) -> some View {
        let font = role.font(textSize, strong: strong)
        content
            .font(digits ? font.monospacedDigit() : font)
            .tracking(role.tracking(textSize))
            .lineSpacing(role.lineSpacing(textSize))
    }
}

/// Applies the user's text size, and sets kanji and line breaks as Japanese whatever the
/// system language is. macOS itself opens an eighth of an em between Japanese and Latin
/// letters or digits, so the app adds no spacing there.
private struct AppTypography: ViewModifier {
    @AppStorage(TextSize.key) private var textSize = TextSize.medium

    func body(content: Content) -> some View {
        content.environment(\.textSize, textSize).japaneseTypesetting()
    }
}

extension View {
    /// Sets the font, letter spacing, and line spacing for a role. `digits` gives numbers one
    /// width, for times and counts that change or line up.
    func type(_ role: TextRole, strong: Bool = false, digits: Bool = false) -> some View {
        modifier(TypeStyle(role: role, strong: strong, digits: digits))
    }

    /// For the root of each scene.
    func appTypography() -> some View { modifier(AppTypography()) }

    func japaneseTypesetting() -> some View { typesettingLanguage(Locale.Language(identifier: "ja")) }
}

/// Wraps text at the narrowest width that keeps its line count, so the last line is never one
/// or two stray characters. Line breaks themselves stay the system's, which keeps 、。」 off
/// the start of a line.
struct BalancedLines: Layout {
    let maxWidth: CGFloat
    var isOn = true

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let text = subviews.first else { return .zero }
        let full = text.sizeThatFits(ProposedViewSize(width: min(maxWidth, proposal.width ?? maxWidth), height: nil))
        let oneLine = text.sizeThatFits(.unspecified).height
        guard isOn, full.height > oneLine * 1.5 else { return full }
        // With n lines, no width under (n - 1) / n of the full one can hold the text.
        let lines = max((full.height / oneLine).rounded(.up), 2)
        var (low, high) = (full.width * (lines - 1) / lines, full.width)
        while high - low > 2 {
            let middle = (low + high) / 2
            if text.sizeThatFits(ProposedViewSize(width: middle, height: nil)).height <= full.height { high = middle } else { low = middle }
        }
        return CGSize(width: high.rounded(.up), height: full.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}
