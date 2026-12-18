import AppKit
import ApplicationServices

/// One AX element, flattened to the attributes we look at.
/// `path` is the child-index path from the Meet web area ("" is the web area itself).
struct Node: Codable, Equatable {
    var path: String
    var role: String?
    var subrole: String?
    var title: String?
    var desc: String?
    var value: String?
    var help: String?
    var domId: String?
    var classes: [String]?
    var x: Int?
    var y: Int?
    var w: Int?
    var h: Int?
}

enum AX {
    /// Chromium browsers that may hold the Meet tab, in the order we look at them.
    static let browserBundleIDs = ["com.google.Chrome", "company.thebrowser.dia", "company.thebrowser.Browser"]

    static let nodeAttributes: [String] = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
        kAXValueAttribute, kAXHelpAttribute, "AXDOMIdentifier", "AXDOMClassList",
        kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute,
    ]

    static func trusted(prompt: Bool) -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([key: prompt] as CFDictionary)
    }

    static func runningBrowsers() -> [(bundleID: String, pid: pid_t)] {
        browserBundleIDs.compactMap { id in
            NSRunningApplication.runningApplications(withBundleIdentifier: id).first.map { (id, $0.processIdentifier) }
        }
    }

    /// The AXError raw value of reading AXWindows, to tell "no permission" from "no windows".
    static func windowsError(_ app: AXUIElement) -> Int32 {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &v).rawValue
    }

    /// Asks Chromium to build its web-content accessibility tree.
    /// Returns the AXError raw values for (AXManualAccessibility, AXEnhancedUserInterface).
    static func enableWebAccessibility(app: AXUIElement, enhanced: Bool) -> (manual: Int32, enhanced: Int32?) {
        let m = AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        var e: Int32?
        if enhanced {
            e = AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue).rawValue
        }
        return (m.rawValue, e)
    }

    static func attr(_ el: AXUIElement, _ name: String) -> CFTypeRef? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success else { return nil }
        return v
    }

    static func string(_ el: AXUIElement, _ name: String) -> String? {
        attr(el, name).flatMap(stringValue)
    }

    static func children(_ el: AXUIElement) -> [AXUIElement] {
        (attr(el, kAXChildrenAttribute) as? [AXUIElement]) ?? []
    }

    static func windows(_ app: AXUIElement) -> [AXUIElement] {
        (attr(app, kAXWindowsAttribute) as? [AXUIElement]) ?? []
    }

    static func stringValue(_ v: CFTypeRef) -> String? {
        if let s = v as? String { return s }
        if let u = v as? URL { return u.absoluteString }
        if let n = v as? NSNumber { return n.stringValue }
        return nil
    }

    /// Reads one element's attributes and children in a single IPC round trip.
    static func read(_ el: AXUIElement, path: String) -> (Node, [AXUIElement]) {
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

/// A Meet tab found in Chrome's AX tree.
struct MeetArea {
    var element: AXUIElement
    var window: AXUIElement
    var minimized: Bool
}

enum Finder {
    /// Finds AXWebArea elements whose URL is on meet.google.com.
    /// Chrome only exposes the active tab of each window, so a Meet tab in the background is not found.
    static func meetAreas(app: AXUIElement) -> [MeetArea] {
        var found: [MeetArea] = []
        for w in AX.windows(app) {
            let minimized = (AX.attr(w, kAXMinimizedAttribute) as? Bool) ?? false
            var stack: [(AXUIElement, Int)] = [(w, 0)]
            while let (el, depth) = stack.popLast() {
                if AX.string(el, kAXRoleAttribute) == "AXWebArea" {
                    if let url = AX.string(el, "AXURL"), url.contains("meet.google.com") {
                        found.append(MeetArea(element: el, window: w, minimized: minimized))
                    }
                    continue
                }
                if depth < 25 { stack.append(contentsOf: AX.children(el).map { ($0, depth + 1) }) }
            }
        }
        return found
    }

    /// Walks the subtree under `root`, depth first, in child order.
    static func walk(_ root: AXUIElement, maxNodes: Int = 20000) -> [Node] {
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
