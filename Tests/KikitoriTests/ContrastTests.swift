import AppKit
import SwiftUI
import XCTest
@testable import Kikitori

/// WCAG 2 contrast of the theme's colors, in both modes: 4.5:1 for text, 3:1 for marks.
final class ContrastTests: XCTestCase {
    private let surfaces: [(String, Color)] = [("page", Theme.page), ("hover", Theme.hover), ("fill", Theme.fill)]

    func testTheFormulaMatchesKnownValues() {
        XCTAssertEqual(ratio(NSColor.white, on: NSColor.black), 21, accuracy: 0.01)
        XCTAssertEqual(ratio(NSColor(srgbRed: 0x76 / 255, green: 0x76 / 255, blue: 0x76 / 255, alpha: 1), on: .white), 4.54, accuracy: 0.01)
    }

    func testEveryTextColorReadsOnEverySurface() {
        for (textName, text) in [("ink", Theme.ink), ("secondaryInk", Theme.secondaryInk), ("faintInk", Theme.faintInk)] {
            for (name, surface) in surfaces { check("\(textName) on \(name)", text, on: surface, atLeast: 4.5) }
        }
    }

    func testTextOnFilledButtonsMyBubblesAndTheDockReads() {
        check("onAccent on accent", Theme.onAccent, on: Theme.accent, atLeast: 4.5)
        check("the key on the main button", Theme.onAccent.opacity(0.7), on: Theme.accent, atLeast: 4.5)
        check("onDock on dock", Theme.onDock, on: Theme.dock, atLeast: 4.5)
        check("onDockFaint on dock", Theme.onDockFaint, on: Theme.dock, atLeast: 4.5)
        check("停止", Theme.onDockButton, on: Theme.dockButton, atLeast: 4.5)
        check("the key on 停止", Theme.onDockButton.opacity(0.7), on: Theme.dockButton, atLeast: 4.5)
    }

    func testTheFocusRingAndTheRecordingMarksStandOut() {
        for (name, surface) in surfaces { check("focus ring on \(name)", Theme.accent, on: surface, atLeast: 3) }
        check("recording dot on the dock", Theme.record, on: Theme.dock, atLeast: 3)
        check("stop square on 停止", Theme.record, on: Theme.dockButton, atLeast: 3)
    }

    private func check(_ name: String, _ color: Color, on background: Color, atLeast minimum: Double) {
        for mode in [NSAppearance.Name.aqua, .darkAqua] {
            NSAppearance(named: mode)!.performAsCurrentDrawingAppearance {
                let value = ratio(NSColor(color), on: NSColor(background))
                XCTAssertGreaterThanOrEqual(value, minimum, "\(name), \(mode.rawValue)")
            }
        }
    }

    /// The contrast of `color`, blended onto an opaque `background`.
    private func ratio(_ color: NSColor, on background: NSColor) -> Double {
        let (front, back) = (color.usingColorSpace(.sRGB)!, background.usingColorSpace(.sRGB)!)
        func luminance(_ c: [CGFloat]) -> Double {
            let linear = c.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
        }
        let b = [back.redComponent, back.greenComponent, back.blueComponent]
        let f = zip([front.redComponent, front.greenComponent, front.blueComponent], b)
            .map { $0 * front.alphaComponent + $1 * (1 - front.alphaComponent) }
        let (x, y) = (luminance(f), luminance(b))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
}
