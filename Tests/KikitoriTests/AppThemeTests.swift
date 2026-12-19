import AppKit
import SwiftUI
import XCTest
@testable import Kikitori

@MainActor
final class AppThemeTests: XCTestCase {
    override func tearDown() async throws { NSApplication.shared.appearance = nil }

    func testAChoiceReachesWindowsThatAreOpenAndOnesOpenedLater() {
        let open = NSWindow()
        for (theme, name, page) in [(AppTheme.light, NSAppearance.Name.aqua, 0xFBFAF6), (.dark, .darkAqua, 0x1A1917)] {
            theme.apply()
            for window in [open, NSWindow(), NSPanel()] {
                XCTAssertEqual(window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]), name)
                XCTAssertEqual(hex(Theme.page, in: window), page)
            }
        }
    }

    func testAutomaticLeavesItToTheSystem() {
        AppTheme.dark.apply()
        AppTheme.automatic.apply()
        XCTAssertNil(NSApplication.shared.appearance)
    }

    func testTheChoiceIsKeptAndStartsAsAutomatic() {
        let suite = "kikitori-theme-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(AppTheme.current(in: defaults), .automatic)
        for theme in AppTheme.allCases {
            defaults.set(theme.rawValue, forKey: AppTheme.key)
            XCTAssertEqual(AppTheme.current(in: defaults), theme)
        }
    }

    private func hex(_ color: Color, in window: NSWindow) -> Int {
        var value = 0
        window.effectiveAppearance.performAsCurrentDrawingAppearance {
            let c = NSColor(color).usingColorSpace(.sRGB)!
            value = [c.redComponent, c.greenComponent, c.blueComponent].reduce(0) { $0 << 8 | Int(($1 * 255).rounded()) }
        }
        return value
    }
}
