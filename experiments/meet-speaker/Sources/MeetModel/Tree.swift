/// The accessibility tree in one shape for every source: macOS AX (AXUIElement) and Chrome DevTools
/// Protocol (Accessibility.getFullAXTree). The Meet rules only see this type.
public struct TreeNode: Codable, Equatable, Sendable {
    public var role: Role
    /// The accessible name: aria-label, or the text of a static text node.
    public var name: String?
    /// The accessible description (aria-description, title).
    public var description: String?
    /// DOM classes. Meet's are obfuscated and change, so rules use them only as a last resort.
    public var classes: [String]
    /// The widest colored border or outline drawn on this node, from computed style. CDP can read
    /// it; macOS AX cannot, so it is nil there.
    public var frame: Frame?
    public var children: [TreeNode]

    public init(role: Role, name: String? = nil, description: String? = nil, classes: [String] = [],
                frame: Frame? = nil, children: [TreeNode] = []) {
        self.role = role
        self.name = name.flatMap { $0.isEmpty ? nil : $0 }
        self.description = description.flatMap { $0.isEmpty ? nil : $0 }
        self.classes = classes
        self.frame = frame
        self.children = children
    }

    /// Visits this node and its descendants in document order.
    public func forEach(_ body: (TreeNode) -> Void) {
        body(self)
        for c in children { c.forEach(body) }
    }

    /// The text a sighted user reads inside this node, in order.
    public var texts: [String] {
        var parts: [String] = []
        forEach { n in if n.role == .text, let s = n.name { parts.append(s) } }
        return parts
    }
}

/// A border, outline, or inset box-shadow that frames a node.
public struct Frame: Codable, Equatable, Sendable {
    /// CSS pixels.
    public var width: Double
    /// Whether the color is a hue (Meet's blue speaker frame), not white, black, gray, or transparent.
    public var colored: Bool

    public init(width: Double, colored: Bool) {
        self.width = width
        self.colored = colored
    }
}

/// Roles normalized across sources, so the same page gives the same tree from CDP and from macOS AX.
/// Where macOS loses a distinction (it exposes list items and plain containers both as AXGroup),
/// both sources collapse to the coarser role.
public enum Role: String, Codable, Sendable, CaseIterable {
    case document, group, text, button, list, image, region, heading, toolbar, other

    /// Chromium's internal role names, as CDP reports them.
    public init(cdp: String) {
        switch cdp {
        case "RootWebArea", "WebArea": self = .document
        case "generic", "none", "group", "GenericContainer", "Section", "paragraph", "LabelText", "listitem", "ListItem":
            self = .group
        case "StaticText", "text": self = .text
        case "button", "toggleButton", "ToggleButton", "PopUpButton": self = .button
        case "list": self = .list
        case "img", "image", "Image": self = .image
        case "region", "complementary", "main", "navigation", "dialog", "banner", "contentinfo": self = .region
        case "heading": self = .heading
        case "toolbar": self = .toolbar
        default: self = .other
        }
    }

    /// macOS AX roles and subroles, as Chromium exposes web content to them.
    public init(ax role: String?, subrole: String?) {
        switch (role, subrole) {
        case ("AXWebArea", _): self = .document
        case ("AXStaticText", _): self = .text
        case ("AXButton", _), ("AXPopUpButton", _), ("AXCheckBox", "AXToggle"?): self = .button
        case ("AXList", _): self = .list
        case ("AXGroup", let s?) where s.hasPrefix("AXLandmark") || s == "AXApplicationDialog": self = .region
        case ("AXGroup", _), ("AXSection", _), ("AXUnknown", _): self = .group
        case ("AXImage", _): self = .image
        case ("AXHeading", _): self = .heading
        case ("AXToolbar", _): self = .toolbar
        default: self = .other
        }
    }
}
