import AppKit
import SwiftUI
import XCTest
@testable import Kikitori

@MainActor
final class NoticeBannerTests: XCTestCase {
    /// A split view measures its columns at no width at all, where a text that insists on its height
    /// is a letter wide and taller than the window. Then 録音開始 and the notice itself slid out of sight.
    func testANoticeAboveTheDetailLeavesTheListInTheWindow() throws {
        let notice = Notice(text: "\(TranscriptionError.missingAPIKey) 録音は続けます。", tone: .warning, opensSettings: true, dismissible: true)
        let size = CGSize(width: 900, height: 500)
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -20000, y: -20000), size: size),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: NavigationSplitView { Text("会議") } detail: {
            VStack(spacing: 0) {
                NoticeBanner(notice: notice)
                Placeholder(text: "会議")
            }
        }.frame(width: size.width, height: size.height))
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        func splitView(in view: NSView) -> NSSplitView? {
            view as? NSSplitView ?? view.subviews.lazy.compactMap(splitView).first
        }
        let split = try XCTUnwrap(splitView(in: XCTUnwrap(window.contentView)))
        XCTAssertLessThanOrEqual(split.frame.height, size.height)
        XCTAssertLessThanOrEqual(split.fittingSize.height, size.height)
    }
}
