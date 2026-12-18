#if os(macOS)
import AppKit
import ApplicationServices
import MeetModel
import SpeakerCues

/// Where readings of the meeting page come from. Nil means the page cannot be believed right now.
public protocol MeetPageSource: AnyObject {
    func look() -> Reading?
    /// Undoes what reading needed in other apps.
    func close()
}

/// Reads the Google Meet tab of a Chromium browser, or the small window Meet opens when the tab is
/// hidden, through accessibility. Use from one queue.
public final class MeetPage: MeetPageSource {
    /// The switch each browser needs before it exposes web pages. Chrome has no
    /// AXManualAccessibility; setting AXEnhancedUserInterface returns an error there but works.
    static let switches = [
        "com.google.Chrome": "AXEnhancedUserInterface",
        "company.thebrowser.dia": "AXManualAccessibility",
        "company.thebrowser.Browser": "AXManualAccessibility",
    ]

    /// Whether a window of process `pid` with these bounds can be seen.
    public typealias Sight = (_ pid: pid_t, _ bounds: Rect) -> Bool

    private struct Found { var area: MeetArea; var pid: pid_t; var title: String? }

    private let isVisible: Sight
    private var pages: [Found] = []
    private var lastSearch = -Double.infinity
    private var lastListing = -Double.infinity
    private var browsers: [pid_t: AXUIElement] = [:]
    private var switchedOn: [(app: AXUIElement, name: String)] = []

    public init(isVisible: @escaping Sight = MeetPage.isOnScreen) {
        self.isVisible = isVisible
        // For every call this process makes; the default of 6 s would stall the readings.
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 1)
    }

    public func look() -> Reading? { Reading.believed(in: views(), host: Finder.host) }

    /// Every window that shows the call right now, as found. `wanted` leaves windows out.
    public func views(where wanted: (MeetArea) -> Bool = { _ in true }) -> [PageView] {
        let now = ProcessInfo.processInfo.systemUptime
        // A browser lists only the tab in front, and its window's title changes with the tab.
        let tabChanged = pages.contains { AX.string($0.area.window, kAXTitleAttribute) != $0.title }
        if tabChanged || now - lastSearch > (pages.isEmpty ? 2 : 1) {
            search(at: now)
        }
        return pages.filter { wanted($0.area) }.map { page in
            let area = page.area
            let visible = AX.attr(area.window, kAXMinimizedAttribute) as? Bool != true
                && AX.bounds(area.window).map { isVisible(page.pid, $0) } ?? false
            return PageView(url: area.url, labels: area.labels, isVisible: visible,
                            nodes: visible ? Finder.walk(area.element) : [])
        }
    }

    public func close() {
        for (app, name) in switchedOn { AXUIElementSetAttributeValue(app, name as CFString, kCFBooleanFalse) }
        (switchedOn, browsers, pages) = ([], [:], [])
    }

    private func search(at now: Double) {
        lastSearch = now
        if now - lastListing > 5 {
            lastListing = now
            listBrowsers()
        }
        pages = browsers.flatMap { pid, app in
            Finder.meetAreas(app: app).map { Found(area: $0, pid: pid, title: AX.string($0.window, kAXTitleAttribute)) }
        }
    }

    private func listBrowsers() {
        var running: [pid_t: AXUIElement] = [:]
        for (bundleID, name) in Self.switches {
            for process in NSRunningApplication.runningApplications(withBundleIdentifier: bundleID) {
                let pid = process.processIdentifier
                if let known = browsers[pid] { running[pid] = known; continue }
                let app = AXUIElementCreateApplication(pid)
                running[pid] = app
                // Left alone when something else, such as VoiceOver, already turned it on.
                guard AX.attr(app, name) as? Bool != true else { continue }
                AXUIElementSetAttributeValue(app, name as CFString, kCFBooleanTrue)
                switchedOn.append((app, name))
            }
        }
        browsers = running
    }

    /// Asks the window server, which needs no screen recording permission for bounds.
    public static func isOnScreen(pid: pid_t, bounds: Rect) -> Bool {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        var windows: [WindowSight.Window] = []
        var matches: [UInt32] = []
        for info in list {
            guard let id = info[kCGWindowNumber as String] as? UInt32,
                  let b = info[kCGWindowBounds as String] as? [String: Double],
                  let x = b["X"], let y = b["Y"], let w = b["Width"], let h = b["Height"] else { continue }
            windows.append(.init(id: id, bounds: Rect(x: x, y: y, w: w, h: h),
                                 level: info[kCGWindowLayer as String] as? Int ?? 0,
                                 alpha: info[kCGWindowAlpha as String] as? Double ?? 1))
            if info[kCGWindowOwnerPID as String] as? pid_t == pid,
               abs(x - bounds.x) < 2, abs(y - bounds.y) < 2, abs(w - bounds.w) < 2, abs(h - bounds.h) < 2 {
                matches.append(id)
            }
        }
        var count: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        CGGetActiveDisplayList(16, &ids, &count)
        let displays = ids.prefix(Int(count)).map { id -> Rect in
            let b = CGDisplayBounds(id)
            return Rect(x: b.minX, y: b.minY, w: b.width, h: b.height)
        }
        // Two windows of the same size in the same place look alike here, so both must be visible.
        return !matches.isEmpty && matches.allSatisfy { WindowSight.isVisible($0, onScreen: windows, displays: displays) }
    }
}
#endif
