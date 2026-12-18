import MeetModel

/// Whether any of a window can be seen, from the windows in front of it. Chromium stops updating
/// a page when its window is fully covered, off every display, or minimized.
public enum WindowSight {
    public struct Window: Equatable, Sendable {
        public var id: UInt32
        public var bounds: Rect
        /// The window level: 0 for ordinary windows, 3 for floating panels, 20 and up for the Dock,
        /// the menu bar, and overlays.
        public var level: Int
        public var alpha: Double

        public init(id: UInt32, bounds: Rect, level: Int = 0, alpha: Double = 1) {
            self.id = id
            self.bounds = bounds
            self.level = level
            self.alpha = alpha
        }
    }

    /// A sliver this small counts as hidden: rounded corners leave one when a window covers another
    /// of the same size.
    static let leastVisible = 0.01

    /// `onScreen` lists the windows on the current space, front to back. Levels from 20 up do not
    /// count as covering, because their windows are mostly transparent at full alpha.
    public static func isVisible(_ id: UInt32, onScreen: [Window], displays: [Rect]) -> Bool {
        guard let index = onScreen.firstIndex(where: { $0.id == id }) else { return false }
        let window = onScreen[index]
        guard window.bounds.area > 0 else { return false }
        var rest = displays.compactMap { window.bounds.intersection($0) }
        for cover in onScreen[..<index] where cover.level < 20 && cover.alpha >= 1 {
            rest = rest.flatMap { subtract(cover.bounds, from: $0) }
        }
        return rest.map(\.area).reduce(0, +) / window.bounds.area > leastVisible
    }

    private static func subtract(_ cover: Rect, from r: Rect) -> [Rect] {
        guard let hole = r.intersection(cover) else { return [r] }
        return [
            Rect(x: r.x, y: r.y, w: r.w, h: hole.y - r.y),
            Rect(x: r.x, y: hole.y + hole.h, w: r.w, h: r.y + r.h - hole.y - hole.h),
            Rect(x: r.x, y: hole.y, w: hole.x - r.x, h: hole.h),
            Rect(x: hole.x + hole.w, y: hole.y, w: r.x + r.w - hole.x - hole.w, h: hole.h),
        ].filter { $0.area > 0 }
    }
}
