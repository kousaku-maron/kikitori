#if os(macOS)
import MeetModel
import AppKit
import ApplicationServices

public enum AX {
    /// Chromium browsers that may hold the Meet tab, in the order we look at them.
    static let browserBundleIDs = ["com.google.Chrome", "company.thebrowser.dia", "company.thebrowser.Browser"]

    static let nodeAttributes: [String] = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
        kAXValueAttribute, kAXHelpAttribute, "AXDOMIdentifier", "AXDOMClassList",
        kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute,
    ]

    public static func trusted(prompt: Bool) -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([key: prompt] as CFDictionary)
    }

    public static func runningBrowsers() -> [(bundleID: String, pid: pid_t)] {
        browserBundleIDs.compactMap { id in
            NSRunningApplication.runningApplications(withBundleIdentifier: id).first.map { (id, $0.processIdentifier) }
        }
    }

    /// The AXError raw value of reading AXWindows, to tell "no permission" from "no windows".
    public static func windowsError(_ app: AXUIElement) -> Int32 {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &v).rawValue
    }

    /// Asks Chromium to build its web-content accessibility tree.
    /// Returns the AXError raw values for (AXManualAccessibility, AXEnhancedUserInterface).
    public static func enableWebAccessibility(app: AXUIElement, enhanced: Bool) -> (manual: Int32, enhanced: Int32?) {
        let m = AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        var e: Int32?
        if enhanced {
            e = AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue).rawValue
        }
        return (m.rawValue, e)
    }

    public static func attr(_ el: AXUIElement, _ name: String) -> CFTypeRef? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success else { return nil }
        return v
    }

    public static func string(_ el: AXUIElement, _ name: String) -> String? {
        attr(el, name).flatMap(stringValue)
    }

    public static func bounds(_ el: AXUIElement) -> Rect? {
        guard let p = attr(el, kAXPositionAttribute), CFGetTypeID(p) == AXValueGetTypeID(),
              let s = attr(el, kAXSizeAttribute), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var (point, size) = (CGPoint.zero, CGSize.zero)
        guard AXValueGetValue(p as! AXValue, .cgPoint, &point), AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
        return Rect(x: point.x, y: point.y, w: size.width, h: size.height)
    }

    public static func children(_ el: AXUIElement) -> [AXUIElement] {
        (attr(el, kAXChildrenAttribute) as? [AXUIElement]) ?? []
    }

    public static func windows(_ app: AXUIElement) -> [AXUIElement] {
        (attr(app, kAXWindowsAttribute) as? [AXUIElement]) ?? []
    }

    public static func stringValue(_ v: CFTypeRef) -> String? {
        if let s = v as? String { return s }
        if let u = v as? URL { return u.absoluteString }
        if let n = v as? NSNumber { return n.stringValue }
        return nil
    }

    /// Reads one element's attributes and children in a single IPC round trip.
    public static func read(_ el: AXUIElement, path: String) -> (Node, [AXUIElement]) {
        var values: CFArray?
        let names = nodeAttributes as CFArray
        var node = Node(path: path)
        guard AXUIElementCopyMultipleAttributeValues(el, names, AXCopyMultipleAttributeOptions(rawValue: 0), &values) == .success,
              let arr = values as? [AnyObject] else { return (node, []) }
        func at(_ i: Int) -> CFTypeRef? {
            let v = arr[i]
            // Missing attributes come back as an AXValue of type .axError.
            if CFGetTypeID(v) == AXValueGetTypeID(), AXValueGetType(v as! AXValue) == .axError { return nil }
            return v
        }
        node.role = at(0).flatMap(stringValue)
        node.subrole = at(1).flatMap(stringValue)
        node.title = at(2).flatMap(stringValue).flatMap(nonEmpty)
        node.desc = at(3).flatMap(stringValue).flatMap(nonEmpty)
        node.value = at(4).flatMap(stringValue).flatMap(nonEmpty).map { String($0.prefix(200)) }
        node.help = at(5).flatMap(stringValue).flatMap(nonEmpty)
        node.domId = at(6).flatMap(stringValue).flatMap(nonEmpty)
        if let c = at(7) as? [String], !c.isEmpty { node.classes = c }
        if let p = at(8), CFGetTypeID(p) == AXValueGetTypeID() {
            var pt = CGPoint.zero
            if AXValueGetValue(p as! AXValue, .cgPoint, &pt) { node.x = Int(pt.x); node.y = Int(pt.y) }
        }
        if let s = at(9), CFGetTypeID(s) == AXValueGetTypeID() {
            var sz = CGSize.zero
            if AXValueGetValue(s as! AXValue, .cgSize, &sz) { node.w = Int(sz.width); node.h = Int(sz.height) }
        }
        let kids = (at(10) as? [AXUIElement]) ?? []
        return (node, kids)
    }

    private static func nonEmpty(_ s: String) -> String? { s.isEmpty ? nil : s }
}

/// A web area in a browser window that shows a Meet call.
public struct MeetArea {
    public var place: Place
    public var url: String?
    public var labels: [String]
    public var element: AXUIElement
    public var window: AXUIElement
    public var minimized: Bool
}

public enum Finder {
    nonisolated(unsafe) public static var host = "meet.google.com"

    /// Finds the Meet tabs and Meet's small windows.
    /// Chrome only exposes the active tab of each window, so a Meet tab in the background is not found.
    public static func meetAreas(app: AXUIElement) -> [MeetArea] {
        var found: [MeetArea] = []
        for w in AX.windows(app) {
            let minimized = (AX.attr(w, kAXMinimizedAttribute) as? Bool) ?? false
            var webAreas: [AXUIElement] = []
            var texts: [AXUIElement] = []
            var stack: [(AXUIElement, Int)] = [(w, 0)]
            while let (el, depth) = stack.popLast() {
                switch AX.string(el, kAXRoleAttribute) {
                case "AXWebArea": webAreas.append(el); continue
                case "AXStaticText": texts.append(el)
                default: break
                }
                if depth < 25 { stack.append(contentsOf: AX.children(el).map { ($0, depth + 1) }) }
            }
            for area in webAreas {
                let url = AX.string(area, "AXURL")
                var labels: [String] = []  // read only when the address does not decide
                guard let place = Place(url: url, labels: {
                    labels = texts.compactMap { AX.string($0, kAXValueAttribute) }
                    return labels
                }(), host: host) else { continue }
                found.append(MeetArea(place: place, url: url, labels: labels, element: area, window: w, minimized: minimized))
            }
        }
        return found
    }

    /// Walks the subtree under `root`, depth first, in child order.
    public static func walk(_ root: AXUIElement, maxNodes: Int = 20000) -> [Node] {
        var out: [Node] = []
        var stack: [(AXUIElement, String)] = [(root, "")]
        while let (el, path) = stack.popLast(), out.count < maxNodes {
            let (node, kids) = AX.read(el, path: path)
            out.append(node)
            for (i, k) in kids.enumerated().reversed() {
                stack.append((k, path.isEmpty ? "\(i)" : "\(path).\(i)"))
            }
        }
        return out
    }
}

#endif
