import Foundation
import XCTest
@testable import MeetModel

final class PlaceTests: XCTestCase {
    private struct Window: Decodable {
        struct Expected: Decodable {
            var place: Place
            var tiles: [String]
            var speaking: [String]
            var muted: [String]
            var unreadable: [String]?
            var micMuted: Bool?
        }
        var label: String
        var url: String
        var nodes: [Node]
        var expected: Expected

        /// The web area, re-rooted as `Finder.walk` returns it, and the texts drawn around it.
        func split() throws -> (page: [Node], labels: [String]) {
            let root = try XCTUnwrap(nodes.first { $0.role == "AXWebArea" }).path
            var page: [Node] = [], labels: [String] = []
            for var node in nodes {
                if node.path == root || node.path.hasPrefix(root + ".") {
                    node.path = String(node.path.dropFirst(root.count + 1))
                    page.append(node)
                } else if node.role == "AXStaticText", let text = node.value {
                    labels.append(text)
                }
            }
            return (page, labels)
        }

        func reading() throws -> Reading? {
            let (page, labels) = try split()
            return try Place(url: url, labels: labels, host: PlaceTests.host).map { Meet.extract(try XCTUnwrap(tree(fromAX: page)), in: $0) }
        }
    }

    private static let host = "meet.google.com"

    private func window(_ label: String) throws -> Window {
        let dir = try XCTUnwrap(Bundle.module.url(forResource: "Fixtures", withExtension: nil)).appendingPathComponent("ax-windows")
        return try JSONDecoder().decode(Window.self, from: Data(contentsOf: dir.appendingPathComponent("\(label).json")))
    }

    func testBrowserWindowsShowWhereTheCallIsAndWhoSpeaks() throws {
        for label in ["meet-dia-mini-window-speaking", "meet-dia-mini-window-muted", "meet-dia-page-beside-mini-window",
                      "meet-dia-mini-window-three-people", "meet-dia-mini-window-camera-on-talking",
                      "imitation-chrome-mini-window"] {
            let window = try window(label)
            let reading = try XCTUnwrap(window.reading(), label)
            XCTAssertTrue(reading.inCall, label)
            XCTAssertEqual(reading.place, window.expected.place, label)
            XCTAssertEqual(reading.tiles.map(\.name), window.expected.tiles, label)
            XCTAssertEqual(reading.speaking, window.expected.speaking, label)
            XCTAssertEqual(reading.muted, window.expected.muted, label)
            XCTAssertEqual(reading.unreadable, window.expected.unreadable ?? [], label)
            XCTAssertEqual(reading.micMuted, window.expected.micMuted, label)
        }
    }

    func testOnlyTheBrowsersOwnLabelMakesASmallWindow() {
        func place(_ url: String?, _ labels: [String]) -> Place? { Place(url: url, labels: labels, host: Self.host) }
        XCTAssertEqual(place("about:blank", ["meet.google.com"]), .miniWindow)
        XCTAssertEqual(place(nil, ["meet.google.com"]), .miniWindow)
        XCTAssertNil(place("about:blank", []), "an empty tab")
        XCTAssertNil(place("about:blank", ["music.example.com"]), "another site's small window")
        XCTAssertNil(place("about:blank", ["Notes on meet.google.com"]), "a tab's title in the sidebar")
        XCTAssertNil(place("https://example.com/", ["meet.google.com"]))
    }

    func testThePageIsFoundByItsHost() {
        func place(_ url: String) -> Place? { Place(url: url, labels: [], host: Self.host) }
        XCTAssertEqual(place("https://meet.google.com/code?authuser=0"), .page)
        XCTAssertNil(place("https://accounts.example.com/?continue=https://meet.google.com/code"))
        XCTAssertNil(place("https://meet.google.com.example.com/"))
    }

    // MARK: Both in sight

    func testTheSmallWindowIsBelievedWhileItHasTheTiles() throws {
        let page = try XCTUnwrap(window("meet-dia-page-beside-mini-window").reading())
        let mini = try XCTUnwrap(window("meet-dia-mini-window-speaking").reading())
        XCTAssertEqual(Reading.believed([page, mini]), mini)
        XCTAssertEqual(Reading.believed([mini, page]), mini)
        XCTAssertEqual(Reading.believed([page]), page)
    }

    func testThePageIsBelievedWhenBothHaveTiles() {
        func reading(_ place: Place, inCall: Bool = true) -> Reading {
            Reading(place: place, participants: ["Aoki"], speaking: ["Aoki"], inCall: inCall, tiles: [Tile(name: "Aoki", bounds: nil)])
        }
        XCTAssertEqual(Reading.believed([reading(.miniWindow), reading(.page)]), reading(.page))
        XCTAssertEqual(Reading.believed([reading(.page, inCall: false), reading(.miniWindow)]), reading(.miniWindow))
        XCTAssertNil(Reading.believed([]))
        XCTAssertNil(Reading.believed([reading(.page, inCall: false)]), "the lobby")
    }
}
