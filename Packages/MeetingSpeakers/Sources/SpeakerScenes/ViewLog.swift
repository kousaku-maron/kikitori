import Foundation
import MeetModel

/// ax.jsonl: what `MeetPage` saw at each look. A window is written in full when it appears, and
/// then only the nodes that changed. Positions are left out, because no rule reads them.
public enum ViewLog {
    struct Line: Codable {
        struct Window: Codable {
            var url: String?
            var labels: [String]
            var isVisible: Bool
            /// True when `nodes` is the whole tree.
            var full: Bool?
            var nodes: [Node]?
            var removed: [String]?
            /// What the window showed at some nodes, by path, when it changed. Null where it went away.
            var pictures: [String: Pixels?]?
        }
        var t: Double
        var windows: [Window]
    }

    public static func write(_ looks: [(time: Double, views: [PageView])]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var known: [String: [String: Node]] = [:]
        var shown: [String: [String: Pixels]] = [:]
        var data = Data()
        for (time, views) in looks {
            let windows = views.map { view -> Line.Window in
                var window = Line.Window(url: view.url, labels: view.labels, isVisible: view.isVisible)
                guard view.isVisible else { return window }
                let now = Dictionary(view.nodes.map { node in
                    var node = node
                    (node.x, node.y, node.w, node.h) = (nil, nil, nil, nil)
                    return (node.path, node)
                }, uniquingKeysWith: { a, _ in a })
                let before = known[key(view.url)]
                known[key(view.url)] = now
                window.full = before == nil ? true : nil
                let changed = now.values.filter { before?[$0.path] != $0 }.sorted { $0.path < $1.path }
                let removed = (before ?? [:]).keys.filter { now[$0] == nil }.sorted()
                window.nodes = changed.isEmpty ? nil : changed
                window.removed = removed.isEmpty ? nil : removed
                let showed = shown[key(view.url)] ?? [:]
                shown[key(view.url)] = view.pictures
                var pictures = view.pictures.filter { showed[$0.key] != $0.value }.mapValues(Optional.some)
                for path in showed.keys where view.pictures[path] == nil { pictures[path] = .some(nil) }
                window.pictures = pictures.isEmpty ? nil : pictures
                return window
            }
            data += try encoder.encode(Line(t: (time * 1000).rounded() / 1000, windows: windows))
            data.append(0x0A)
        }
        return data
    }

    public static func read(_ data: Data) throws -> [(time: Double, views: [PageView])] {
        var known: [String: [String: Node]] = [:]
        var shown: [String: [String: Pixels]] = [:]
        return try data.split(separator: 0x0A).map { raw in
            let line = try JSONDecoder().decode(Line.self, from: Data(raw))
            return (line.t, line.windows.map { window in
                guard window.isVisible else { return PageView(url: window.url, labels: window.labels, isVisible: false, nodes: []) }
                var nodes = window.full == true ? [:] : known[key(window.url)] ?? [:]
                for path in window.removed ?? [] { nodes[path] = nil }
                for node in window.nodes ?? [] { nodes[node.path] = node }
                known[key(window.url)] = nodes
                for (path, picture) in window.pictures ?? [:] { shown[key(window.url), default: [:]][path] = picture }
                return PageView(url: window.url, labels: window.labels, isVisible: true, nodes: Array(nodes.values),
                                pictures: shown[key(window.url)] ?? [:])
            })
        }
    }

    /// The page and the small window have different addresses.
    private static func key(_ url: String?) -> String { url ?? "" }
}
