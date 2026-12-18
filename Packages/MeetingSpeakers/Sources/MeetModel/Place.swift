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

extension Reading {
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
