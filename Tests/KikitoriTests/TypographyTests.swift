import AppKit
import SwiftUI
import XCTest
@testable import Kikitori

@MainActor
final class TypographyTests: XCTestCase {
    func testTheStandardSizesAre12_13_15_28AndLargerSettingsNeverShrinkARole() {
        XCTAssertEqual([TextRole.caption, .body, .reading, .title].map { $0.size(.medium) }, [12, 13, 15, 28])
        for role in TextRole.allCases {
            XCTAssertLessThanOrEqual(role.size(.small), role.size(.medium))
            XCTAssertLessThan(role.size(.medium), role.size(.large))
            XCTAssertGreaterThanOrEqual(role.size(.small), 11)
        }
    }

    /// Measured on laid-out text, so a change in the system font's own line height shows up here.
    func testRunningTextHasALineHeightOf1_6To1_7() {
        for textSize in TextSize.allCases {
            for role in [TextRole.body, .reading] {
                let pitch = (height(lines: 11, role, textSize) - height(lines: 1, role, textSize)) / 10
                let ratio = pitch / role.size(textSize)
                XCTAssertTrue((1.59...1.71).contains(ratio), "\(role) at \(textSize): \(ratio)")
            }
        }
    }

    private func height(lines: Int, _ role: TextRole, _ textSize: TextSize) -> CGFloat {
        let text = Array(repeating: "会議の記録", count: lines).joined(separator: "\n")
        return NSHostingView(rootView: Text(text).type(role).environment(\.textSize, textSize).fixedSize()).fittingSize.height
    }

    func testBalancedWrappingKeepsTheLineCountAndNarrowsALineWithStrayCharacters() {
        let text = "画面まわりは八割ほど終わっていて、残りは設定画面だけです。"
        let plain = fit(text, balanced: false, width: 380)
        let balanced = fit(text, balanced: true, width: 380)
        XCTAssertGreaterThan(plain.height, 30, "the sample must wrap")
        XCTAssertEqual(balanced.height, plain.height, accuracy: 1)
        XCTAssertLessThan(balanced.width, plain.width * 0.75)
    }

    private func fit(_ text: String, balanced: Bool, width: CGFloat) -> CGSize {
        let label = Text(text).type(.reading)
        let view = balanced ? AnyView(BalancedLines(maxWidth: width) { label }) : AnyView(label.frame(maxWidth: width).fixedSize(horizontal: false, vertical: true))
        let controller = NSHostingController(rootView: view)
        return controller.sizeThatFits(in: CGSize(width: width, height: 10_000))
    }

    /// Lays a bubble's text out at every width from 8 to 30 characters, and reads back what each line starts with.
    func testNoLineStartsWithPunctuation() throws {
        guard #available(macOS 15, *) else { throw XCTSkip("reading SwiftUI's lines needs macOS 15") }
        let text = "はい、「リリース」は、来週。そう、火曜です。ええ、っと、「QA」も、週内に。終わる、はず、です。では、よろしく、お願いします。"
        // The system lets small kana such as っ start a line, the looser of the two usual rules.
        let forbidden = Set("、。」")
        for width in stride(from: CGFloat(120), through: 450, by: 7) {
            let probe = LineProbe()
            let view = NSHostingView(rootView: Text(text).type(.reading).japaneseTypesetting()
                .textRenderer(probe).frame(width: width))
            view.frame = CGRect(x: 0, y: 0, width: width, height: 900)
            view.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            XCTAssertGreaterThan(probe.starts.count, 1, "width \(width) must wrap")
            for start in probe.starts {
                let character = Array(text)[start]
                XCTAssertFalse(forbidden.contains(character), "width \(width): a line starts with \(character)")
            }
        }
    }

    func testReducedMotionKeepsTheRecordButtonStill() {
        let rest = RaisedButtonStyle.Pose(hovering: false, pressed: false, reduceMotion: false)
        XCTAssertNotEqual(RaisedButtonStyle.Pose(hovering: true, pressed: false, reduceMotion: false), rest)
        for (hovering, pressed) in [(true, false), (false, true), (true, true)] {
            XCTAssertEqual(RaisedButtonStyle.Pose(hovering: hovering, pressed: pressed, reduceMotion: true), rest)
        }
    }
}

/// Draws text as usual and notes the first character of each line.
@available(macOS 15, *)
private final class LineProbe: TextRenderer, @unchecked Sendable {
    private(set) var starts: [Int] = []

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        let firsts = layout.compactMap { line in line.compactMap { $0.characterIndices.min() }.min() }
        starts = firsts.first.map { origin in firsts.map { origin.distance(to: $0) } } ?? []
        for line in layout { context.draw(line) }
    }
}
