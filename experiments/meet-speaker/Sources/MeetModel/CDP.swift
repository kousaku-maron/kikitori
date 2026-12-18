import Foundation

/// A page captured through Chrome DevTools Protocol by `cdp/capture.mjs`: the reply of
/// Accessibility.getFullAXTree, plus each DOM node's classes (from DOM.getDocument), keyed by
/// backendDOMNodeId.
public struct CDPSnapshot: Codable, Sendable {
    public var label: String?
    public var axNodes: [CDPAXNode]
    public var classes: [String: [String]]
    /// What the page says is true, for tests.
    public var expected: Reading?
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
            let cls = n.backendDOMNodeId.flatMap { classes[String($0)] } ?? []
            return TreeNode(role: ignored ? .group : Role(cdp: roleName),
                            name: ignored ? nil : n.name?.value?.string,
                            description: ignored ? nil : n.description?.value?.string,
                            classes: cls, children: kids)
        }
        return convert(root)
    }
}
