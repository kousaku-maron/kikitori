/// Where a Meet call is drawn: its tab, or the small window (document picture-in-picture) that Meet
/// opens by itself when the tab is hidden and moves the tiles into.
public enum Place: String, Codable, Sendable {
    case page, miniWindow

    /// Tells a web area of a browser window apart by its address. The small window's page is
    /// `about:blank`, so there the browser's own label of who opened it decides. The window's kind
    /// and title do not: Dia shows a system dialog without a title, Chrome an ordinary window.
    ///
    /// `labels` are the texts the browser draws around the page. Text inside the page does not count,
    /// because any site could write it.
    public init?(url: String?, labels: @autoclosure () -> [String], host: String) {
        if let site = url.flatMap(Self.site) {
            guard site == host else { return nil }
            self = .page
        } else {
            guard labels().contains(host) else { return nil }
            self = .miniWindow
        }
    }

    /// The host of an address, with its port. Nil when it names none, as `about:blank` does.
    private static func site(_ url: String) -> String? {
        guard let start = url.range(of: "://")?.upperBound else { return nil }
        let site = url[start...].prefix { !"/?#".contains($0) }
        return site.isEmpty ? nil : String(site)
    }
}

/// What one look at a browser window that may hold the call found, before anything is decided.
public struct PageView: Equatable, Sendable {
    public var url: String?
    /// The texts the browser draws around the page. Empty when the address alone says what it is.
    public var labels: [String]
    public var isVisible: Bool
    /// The tree under the web area. Empty for a window that cannot be seen, which is not read.
    public var nodes: [Node]
    /// The window's pixels at the microphone icons of `Meet.iconsToSee`, by path. Empty when the
    /// screen may not be read.
    public var pictures: [String: Pixels]

    public init(url: String?, labels: [String], isVisible: Bool, nodes: [Node], pictures: [String: Pixels] = [:]) {
        self.url = url
        self.labels = labels
        self.isVisible = isVisible
        self.nodes = nodes
        self.pictures = pictures
    }
}

extension Reading {
    /// What each window that can be seen says about a call.
    public static func seen(in views: [PageView], host: String) -> [Reading] {
        views.compactMap { view in
            guard view.isVisible, let place = Place(url: view.url, labels: view.labels, host: host),
                  let tree = tree(fromAX: view.nodes, pictures: view.pictures) else { return nil }
            var reading = Meet.extract(tree, in: place)
            if place == .page { reading.call = Meet.call(at: view.url) }
            return reading
        }
    }

    /// What the windows that can be seen say about the call, or nil when none shows it.
    public static func believed(in views: [PageView], host: String) -> Reading? { believed(seen(in: views, host: host)) }

    /// The one reading to believe when the call can be seen in more than one place at once. Tiles are
    /// in one place at a time: while the small window has them, the page is still in the call but
    /// shows none. Should both have tiles, the page has room for more people.
    public static func believed(_ readings: [Reading]) -> Reading? {
        let inCall = readings.filter(\.inCall)
        let withTiles = inCall.filter { !$0.tiles.isEmpty }
        let best = withTiles.isEmpty ? inCall : withTiles
        return best.first { $0.place == .page } ?? best.first
    }
}
