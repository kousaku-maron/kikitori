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
    public var children: [TreeNode]

    public init(role: Role, name: String? = nil, description: String? = nil, classes: [String] = [], children: [TreeNode] = []) {
        self.role = role
        self.name = name.flatMap { $0.isEmpty ? nil : $0 }
        self.description = description.flatMap { $0.isEmpty ? nil : $0 }
        self.classes = classes
        self.children = children
    }

    /// Visits this node and its descendants in document order.
    public func forEach(_ body: (TreeNode) -> Void) {
        body(self)
        for c in children { c.forEach(body) }
    }

    /// The text a sighted user reads inside this node, joined with spaces.
    public var text: String {
        var parts: [String] = []
        forEach { n in if n.role == .text, let s = n.name { parts.append(s) } }
        return parts.joined(separator: " ")
    }
}

/// Roles normalized across sources. Anything a rule does not need collapses into `.group` or `.other`.
public enum Role: String, Codable, Sendable {
    case document, group, text, button, list, listItem, image, region, heading, other

    /// Chromium's internal role names, as CDP reports them.
    public init(cdp: String) {
        switch cdp {
        case "RootWebArea", "WebArea": self = .document
        case "generic", "none", "group", "GenericContainer", "Section", "paragraph", "LabelText": self = .group
        case "StaticText", "text": self = .text
        case "button", "toggleButton", "ToggleButton", "PopUpButton": self = .button
        case "list": self = .list
        case "listitem", "ListItem": self = .listItem
        case "img", "image", "Image": self = .image
        case "region", "complementary", "main", "navigation", "dialog": self = .region
        case "heading": self = .heading
        default: self = .other
        }
    }

    /// macOS AX roles and subroles, as Chromium exposes web content to them.
    public init(ax role: String?, subrole: String?) {
        switch (role, subrole) {
        case ("AXWebArea", _): self = .document
        case ("AXStaticText", _): self = .text
        case ("AXButton", _), ("AXPopUpButton", _), ("AXCheckBox", "AXToggle"): self = .button
        case ("AXList", _): self = .list
        case ("AXGroup", "AXListItem"?): self = .listItem
        case ("AXGroup", "AXLandmarkRegion"?), ("AXGroup", "AXLandmarkMain"?), ("AXGroup", "AXLandmarkComplementary"?),
             ("AXGroup", "AXApplicationDialog"?): self = .region
        case ("AXGroup", _), ("AXSection", _), ("AXUnknown", _): self = .group
        case ("AXImage", _): self = .image
        case ("AXHeading", _): self = .heading
        default: self = .other
        }
    }
}
