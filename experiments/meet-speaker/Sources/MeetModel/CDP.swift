import Foundation

/// A page captured through Chrome DevTools Protocol by `cdp/capture.mjs`: the reply of
/// Accessibility.getFullAXTree, plus each DOM node's classes (DOM.getDocument) and frame styles
/// (DOMSnapshot.captureSnapshot), keyed by backendDOMNodeId.
public struct CDPSnapshot: Codable, Sendable {
    public var label: String?
    public var axNodes: [CDPAXNode]
    public var classes: [String: [String]]
    /// Computed `border-top-width`, `border-top-color`, `outline-width`, `outline-color`.
    public var styles: [String: [String: String]]?
    /// What the page says is true, for tests. Absent in captures of real Meet.
    public var expected: Expected?
}

public struct CDPAXNode: Codable, Sendable {
    public struct Value: Codable, Sendable {
        public var value: AnyScalar?
    }
    public var nodeId: String
    public var parentId: String?
    public var ignored: Bool?
    public var role: Value?
    public var name: Value?
    public var description: Value?
    public var childIds: [String]?
    public var backendDOMNodeId: Int?
}

/// CDP values are strings, numbers, or booleans; we only read them as text.
public struct AnyScalar: Codable, Sendable {
    public var string: String?
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let s = try? c.decode(String.self) { string = s }
        else if let d = try? c.decode(Double.self) { string = String(d) }
        else if let b = try? c.decode(Bool.self) { string = String(b) }
        else { string = nil }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(string)
    }
}

extension CDPSnapshot {
    /// Builds the common tree. Ignored nodes become plain groups, so the DOM nesting (which tile
    /// holds which name) survives; Chromium's InlineTextBox leaves are dropped.
    public func tree() -> TreeNode? {
        let byId = Dictionary(axNodes.map { ($0.nodeId, $0) }, uniquingKeysWith: { a, _ in a })
        guard let root = axNodes.first(where: { $0.parentId == nil }) ?? axNodes.first else { return nil }

        func convert(_ n: CDPAXNode) -> TreeNode? {
            let roleName = n.role?.value?.string ?? "none"
            if roleName == "InlineTextBox" { return nil }
            let ignored = n.ignored ?? false
            let kids = (n.childIds ?? []).compactMap { byId[$0] }.compactMap(convert)
            let key = n.backendDOMNodeId.map(String.init)
            let cls = key.flatMap { classes[$0] } ?? []
            let frame = key.flatMap { styles?[$0] }.flatMap(Self.frame)
            return TreeNode(role: ignored ? .group : Role(cdp: roleName),
                            name: ignored ? nil : n.name?.value?.string,
                            description: ignored ? nil : n.description?.value?.string,
                            classes: cls, frame: frame, children: kids)
        }
        return convert(root)
    }
}

extension CDPSnapshot {
    /// The wider of the border and the outline, or nil when neither is drawn.
    static func frame(_ style: [String: String]) -> Frame? {
        let pairs = [("border-top-width", "border-top-color"), ("outline-width", "outline-color")]
        let frames = pairs.compactMap { w, c -> Frame? in
            guard let width = style[w].flatMap(pixels), width > 0 else { return nil }
            return Frame(width: width, colored: style[c].map(isHue) ?? false)
        }
        return frames.max { $0.width < $1.width }
    }

    static func pixels(_ s: String) -> Double? {
        Double(s.hasSuffix("px") ? String(s.dropLast(2)) : s)
    }

    /// True for an opaque-enough color with a clear hue; false for gray, white, black, transparent.
    static func isHue(_ css: String) -> Bool {
        guard let open = css.firstIndex(of: "("), let close = css.lastIndex(of: ")") else { return false }
        let parts = css[css.index(after: open)..<close]
            .split(whereSeparator: { $0 == "," || $0 == " " || $0 == "/" })
            .compactMap { Double($0) }
        guard parts.count >= 3 else { return false }
        if parts.count >= 4, parts[3] < 0.3 { return false }
        let rgb = parts.prefix(3)
        return rgb.max()! - rgb.min()! >= 40
    }
}
