import Foundation
import MeetModel

/// Takes the people out of what was seen, before anything is written: `Participant A` for a name
/// where Meet shows one, and `AllowedTexts.hidden` for a text that is not known to be Meet's own. Who
/// is who stays in memory, so this must never be encoded or printed.
public struct NameMask {
    private let allowed: AllowedTexts
    private let host: String
    private var letters: [String: String] = [:]
    /// Where texts were hidden, for someone who wants to add a new text of Meet to the list.
    public private(set) var hiddenAt: Set<String> = []

    /// `people` are the names Meet shows, by letter. Anyone else gets the next free letter.
    public init(people: [String: String] = [:], allowed: AllowedTexts, host: String = Scene.host) {
        (self.allowed, self.host) = (allowed, host)
        for (letter, name) in people { letters[AllowedTexts.trim(name)] = "Participant \(letter)" }
    }

    /// Learns the names in `views`, and gives back the views without them.
    public mutating func mask(_ views: [PageView]) -> [PageView] {
        for view in views { learn(view) }
        return views.map { hide($0) }
    }

    private mutating func learn(_ view: PageView) {
        // The places where Meet shows a name: tiles and the people panel.
        if let tree = tree(fromAX: view.nodes) { Meet.extract(tree).participants.forEach { learn($0) } }
        for text in view.nodes.flatMap({ [$0.title, $0.desc, $0.value, $0.help] }) {
            if let text, !allowed.isFixed(text), let person = allowed.personIn(AllowedTexts.trim(text)) { learn(person.name) }
        }
    }

    private mutating func learn(_ name: String) {
        let name = AllowedTexts.trim(name)
        guard letters[name] == nil, !allowed.isFixed(name), !AllowedTexts.isLetter(name), allowed.personIn(name) == nil else { return }
        let free = "ABCDEFGHIJKLMNOPQRSTUVWXYZ".map { "Participant \($0)" }.first { !letters.values.contains($0) }
        letters[name] = free ?? AllowedTexts.hidden
    }

    private mutating func hide(_ view: PageView) -> PageView {
        var view = view
        // An address may hold the meeting code and the account.
        view.url = view.url.map { $0.contains("://") ? "https://\(host)/xxx-xxxx-xxx" : "about:blank" }
        // The browser may draw anything around the page. Only Meet's host decides something.
        view.labels = view.labels.filter { $0 == host }
        // Where the icon is not drawn, the picture is a piece of someone's camera image.
        view.pictures = view.pictures.mapValues { MicIcon($0) == .notDrawn ? Pixels(width: 1, height: 1, rgb: [0, 0, 0])! : $0 }
        for i in view.nodes.indices {
            let place = "\(view.nodes[i].role ?? "?") at \(view.nodes[i].path)"
            for key in [\Node.title, \.desc, \.value, \.help] {
                guard let text = view.nodes[i][keyPath: key] else { continue }
                view.nodes[i][keyPath: key] = hide(text, at: place)
            }
            view.nodes[i].domId = view.nodes[i].domId.flatMap { Self.isToken($0) ? $0 : nil }
            view.nodes[i].classes = view.nodes[i].classes?.filter(Self.isToken)
        }
        return view
    }

    private mutating func hide(_ text: String, at place: String) -> String {
        let trimmed = AllowedTexts.trim(text)
        if let letter = letters[trimmed] { return letter }
        if allowed.isFixed(trimmed) || AllowedTexts.isLetter(trimmed) { return text }
        if let person = allowed.personIn(trimmed) {
            if AllowedTexts.isLetter(person.name) { return text }
            if let letter = letters[AllowedTexts.trim(person.name)] { return trimmed.replacingCharacters(in: person.range, with: letter) }
        }
        hiddenAt.insert(place)
        return AllowedTexts.hidden
    }

    /// What Meet and the browser use for classes and ids.
    public static func isToken(_ text: String) -> Bool { AllowedTexts.matches(text, "^[A-Za-z0-9_-]*$") }
}
