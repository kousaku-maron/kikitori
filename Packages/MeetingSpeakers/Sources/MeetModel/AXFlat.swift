/// One macOS AX element, flattened to the attributes we read, as stored in a trace.
/// `path` is the child-index path from the Meet web area ("" is the web area itself).
public struct Node: Codable, Equatable, Sendable {
    public var path: String
    public var role: String?
    public var subrole: String?
    public var title: String?
    public var desc: String?
    public var value: String?
    public var help: String?
    public var domId: String?
    public var classes: [String]?
    public var x: Int?
    public var y: Int?
    public var w: Int?
    public var h: Int?

    public init(path: String) { self.path = path }
}

extension Node {
    public var bounds: Rect? {
        guard let x, let y, let w, let h else { return nil }
        return Rect(x: Double(x), y: Double(y), w: Double(w), h: Double(h))
    }

    /// Chromium on macOS puts aria-label in AXDescription, visible button text in AXTitle, and the
    /// text of a static text node in AXValue.
    var common: TreeNode {
        let role = Role(ax: role, subrole: subrole)
        let name = role == .text ? (value ?? title) : (title ?? desc)
        // When AXTitle is the name, AXDescription is free to carry the description.
        let description = help ?? (role != .text && title != nil ? desc : nil)
        return TreeNode(role: role, name: name, description: description, classes: classes ?? [], bounds: bounds)
    }
}

/// Rebuilds the common tree from a flat AX node list (any order). Returns nil without a root.
/// `pictures` are what the window showed at some of the nodes, by path.
public func tree(fromAX nodes: [Node], pictures: [String: Pixels] = [:]) -> TreeNode? {
    var children: [String: [Node]] = [:]
    var root: Node?
    for n in nodes {
        if n.path.isEmpty { root = n; continue }
        let parent = n.path.split(separator: ".").dropLast().joined(separator: ".")
        children[parent, default: []].append(n)
    }
    func index(_ p: String) -> Int { Int(p.split(separator: ".").last ?? "") ?? 0 }
    func build(_ n: Node) -> TreeNode {
        var t = n.common
        t.icon = pictures[n.path].map(MicIcon.init)
        t.children = (children[n.path] ?? []).sorted { index($0.path) < index($1.path) }.map(build)
        return t
    }
    return root.map(build)
}
