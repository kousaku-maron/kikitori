#if os(macOS)
import AppKit
import ApplicationServices
import MeetModel
import SpeakerCues

/// Where readings of the meeting page come from.
public protocol MeetPageSource: AnyObject {
    /// What each window that shows the call and can be seen says right now.
    func look() -> [Reading]
    /// Undoes what reading needed in other apps.
    func close()
}

/// Reads the Google Meet tab of a Chromium browser, or the small window Meet opens when the tab is
/// hidden, through accessibility, and through `camera` where accessibility cannot tell. Use from one
/// queue.
public final class MeetPage: MeetPageSource {
    /// The switch each browser needs before it exposes web pages. Chrome has no
    /// AXManualAccessibility; setting AXEnhancedUserInterface returns an error there but works.
    static let switches = [
        "com.google.Chrome": "AXEnhancedUserInterface",
        "company.thebrowser.dia": "AXManualAccessibility",
        "company.thebrowser.Browser": "AXManualAccessibility",
    ]

    /// The window of process `pid` with these bounds, when it can be seen.
    public typealias Sight = (_ pid: pid_t, _ bounds: Rect) -> CGWindowID?

    private struct Found { var area: MeetArea; var pid: pid_t; var title: String? }

    private let visibleWindow: Sight
    private let camera: WindowCamera?
    private let mayUseCamera: () -> Bool
    private var pages: [Found] = []
    private var lastSearch = -Double.infinity
    private var lastListing = -Double.infinity
    private var browsers: [pid_t: AXUIElement] = [:]
    private var switchedOn: [(app: AXUIElement, name: String)] = []

    /// Without a camera, or while `mayUseCamera` says no, the screen is not captured.
    public init(camera: WindowCamera? = nil, mayUseCamera: @escaping () -> Bool = { true },
                visibleWindow: @escaping Sight = MeetPage.windowOnScreen) {
        self.camera = camera
        self.mayUseCamera = mayUseCamera
        self.visibleWindow = visibleWindow
        // For every call this process makes; the default of 6 s would stall the readings.
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 1)
    }

    /// The supported browsers that run now, by the name the user knows, and whether macOS lets this
    /// process read them. One that is slow to answer counts as readable.
    public static func runningBrowsers() -> [(name: String, isReadable: Bool)] {
        switches.keys.sorted().flatMap { id in
            NSRunningApplication.runningApplications(withBundleIdentifier: id).map { process in
                let app = AXUIElementCreateApplication(process.processIdentifier)
                AXUIElementSetMessagingTimeout(app, 1)
                return (process.localizedName ?? id, AX.windowsError(app) != AXError.apiDisabled.rawValue)
            }
        }
    }

    public func look() -> [Reading] { Reading.seen(in: views(), host: Finder.host) }

    /// Every window that shows the call right now, as found. `wanted` leaves windows out.
    public func views(where wanted: (MeetArea) -> Bool = { _ in true }) -> [PageView] {
        let now = ProcessInfo.processInfo.systemUptime
        // A browser lists only the tab in front, and its window's title changes with the tab.
        let tabChanged = pages.contains { AX.string($0.area.window, kAXTitleAttribute) != $0.title }
        if tabChanged || now - lastSearch > (pages.isEmpty ? 2 : 1) {
            search(at: now)
        }
        let camera = camera.flatMap { camera in
            if mayUseCamera() { return camera }
            camera.stop()
            return nil
        }
        defer { camera?.rest() }
        return pages.filter { wanted($0.area) }.map { page in
            let area = page.area
            guard AX.attr(area.window, kAXMinimizedAttribute) as? Bool != true,
                  let bounds = AX.bounds(area.window), let window = visibleWindow(page.pid, bounds) else {
                return PageView(url: area.url, labels: area.labels, isVisible: false, nodes: [])
            }
            let nodes = Finder.walk(area.element)
            var view = PageView(url: area.url, labels: area.labels, isVisible: true, nodes: nodes)
            if let camera {
                let icons = Dictionary(Meet.iconsToSee(in: nodes).compactMap { node in node.bounds.map { (node.path, $0) } },
                                       uniquingKeysWith: { a, _ in a })
                if !icons.isEmpty { view.pictures = camera.pictures(of: window, bounds: bounds, at: icons) }
            }
            return view
        }
    }

    public func close() {
        camera?.stop()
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
    public static func windowOnScreen(pid: pid_t, bounds: Rect) -> CGWindowID? {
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
        return matches.allSatisfy { WindowSight.isVisible($0, onScreen: windows, displays: displays) } ? matches.first : nil
    }
}
#endif
