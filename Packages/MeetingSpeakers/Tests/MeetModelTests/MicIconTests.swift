import Foundation
import XCTest
@testable import MeetModel

/// Draws the icon as Meet does: three round strokes of these heights on a disc, with soft edges.
/// `fill` and `ink` are colors, `behind` is the camera image around the disc.
private func icon(size: Int, strokes: [Double], fill: [Double] = [168, 199, 250], ink: [Double] = [11, 46, 110],
                  behind: [Double] = [160, 140, 120], shift: Double = 0) -> Pixels {
    var rgb: [UInt8] = []
    let fine = 4
    for y in 0..<size {
        for x in 0..<size {
            var sum = [0.0, 0, 0]
            for i in 0..<(fine * fine) {
                let px = (Double(x) + (Double(i % fine) + 0.5) / Double(fine) + shift) / Double(size)
                let py = (Double(y) + (Double(i / fine) + 0.5) / Double(fine) + shift) / Double(size)
                var color = hypot(px - 0.5, py - 0.5) <= 0.5 ? fill : behind
                for (n, height) in strokes.enumerated() {
                    let reach = max(height / 2 - 0.07, 0)
                    if hypot(px - 0.5 - Double(n - 1) * 0.21, max(abs(py - 0.5) - reach, 0)) <= 0.07 { color = ink }
                }
                for c in 0..<3 { sum[c] += color[c] }
            }
            rgb += sum.map { UInt8($0 / Double(fine * fine)) }
        }
    }
    return Pixels(width: size, height: size, rgb: rgb)!
}

final class MicIconTests: XCTestCase {
    /// 24 and 28 points on an ordinary display and on a Retina one.
    private let sizes = [24, 28, 48, 56]

    func testDotsAreSilenceAndBarsAreSound() {
        for size in sizes {
            for shift in [0, 0.5] {
                XCTAssertEqual(MicIcon(icon(size: size, strokes: [0.14, 0.14, 0.14], shift: shift)).hasSound, false, "\(size) \(shift)")
                XCTAssertEqual(MicIcon(icon(size: size, strokes: [0.2, 0.46, 0.2], shift: shift)).hasSound, true, "\(size) \(shift)")
                XCTAssertEqual(MicIcon(icon(size: size, strokes: [0.14, 0.32, 0.14], shift: shift)).hasSound, true, "\(size) \(shift)")
            }
        }
    }

    func testAnythingElseSaysNothing() {
        for size in sizes {
            XCTAssertEqual(MicIcon(icon(size: size, strokes: [0.14, 0.46, 0.14], fill: [68, 71, 70], ink: [196, 199, 197])), .notDrawn, "the gray disc of a muted person")
            XCTAssertEqual(MicIcon(icon(size: size, strokes: [], fill: [160, 140, 120])), .notDrawn, "the camera image")
            XCTAssertEqual(MicIcon(icon(size: size, strokes: [])), .notDrawn, "blue without strokes, such as a sky")
            XCTAssertEqual(MicIcon(icon(size: size, strokes: [0.46, 0.46, 0.46], fill: [11, 46, 110])), .notDrawn, "dark blue")
            XCTAssertEqual(MicIcon(icon(size: size, strokes: [0.46, 0.46, 0.46], shift: Double(size) / 2)), .notDrawn, "not where the tree said")
        }
    }

    func testPicturesAreKeptAsTheyAre() throws {
        let picture = icon(size: 24, strokes: [0.14, 0.14, 0.14])
        XCTAssertEqual(try JSONDecoder().decode(Pixels.self, from: JSONEncoder().encode(picture)), picture)
        XCTAssertNil(Pixels(width: 2, height: 2, rgb: [0]))
        XCTAssertThrowsError(try JSONDecoder().decode(Pixels.self, from: Data(#"{"w":2,"h":2,"rgb":"AAAA"}"#.utf8)))
    }

    // MARK: On the page

    /// A tile with a name. Without `classes` for an icon, it has an audio indicator with `indicator`.
    private func tile(_ i: Int, _ name: String, icon: [String]? = nil, indicator: [String]? = nil) -> [Node] {
        var tile = Node(path: "0.\(i)"), text = Node(path: "0.\(i).0"), mark = Node(path: "0.\(i).1")
        (tile.role, tile.classes) = ("AXGroup", ["oZRSLe"])
        (text.role, text.value) = ("AXStaticText", name)
        (mark.role, mark.classes) = ("AXGroup", icon ?? indicator)
        return [tile, text, mark]
    }

    private func page(_ tiles: [Node]) -> [Node] {
        var root = Node(path: ""), all = Node(path: "0"), leave = Node(path: "1"), panel = Node(path: "2")
        (root.role, all.role) = ("AXWebArea", "AXGroup")
        (leave.role, leave.desc) = ("AXButton", "通話から退出")
        (panel.role, panel.classes) = ("AXGroup", ["JHK7jb"])
        return [root, all, leave, panel] + tiles
    }

    private let open = ["JHK7jb", "Nep7Ue"], muted = ["JHK7jb", "Nep7Ue", "FTMc0c"]

    private func read(_ nodes: [Node], _ pictures: [String: Pixels]) throws -> Reading {
        let view = PageView(url: "https://meet.google.com/x", labels: [], isVisible: true, nodes: nodes, pictures: pictures)
        return try XCTUnwrap(Reading.believed(in: [view], host: "meet.google.com"))
    }

    func testOnlyTheIconsOfOpenMicrophonesOnTilesAreLookedAt() {
        let nodes = page(tile(0, "Aoki", icon: open) + tile(1, "Baba", icon: muted) + tile(2, "Chiba", indicator: ["DYfzY", "gjg47c"]))
        XCTAssertEqual(Meet.iconsToSee(in: nodes).map(\.path), ["0.0.1"])
        XCTAssertEqual(Meet.iconsToSee(in: page(tile(1, "Baba", icon: muted))), [])
    }

    func testTheScreenAnswersForACameraThatIsOn() throws {
        let nodes = page(tile(0, "Aoki", icon: open) + tile(1, "Baba", icon: open) + tile(2, "Chiba", indicator: ["DYfzY", "gjg47c"]))
        let dots = icon(size: 28, strokes: [0.14, 0.14, 0.14]), bars = icon(size: 28, strokes: [0.2, 0.46, 0.3])
        let both = try read(nodes, ["0.0.1": bars, "0.1.1": dots])
        XCTAssertEqual(both.speaking, ["Aoki"])
        XCTAssertEqual(both.bySignal[.screen], ["Aoki"])
        XCTAssertEqual(both.unreadable, [])
        XCTAssertTrue(both.canTellSpeaking)
        XCTAssertNotEqual(both.markers, try read(nodes, ["0.0.1": dots, "0.1.1": dots]).markers)

        let one = try read(nodes, ["0.0.1": bars])
        XCTAssertEqual(one.unreadable, ["Baba"], "Baba may be talking unseen")
        XCTAssertEqual(try read(nodes, [:]).unreadable, ["Aoki", "Baba"], "the screen may not be read")
    }

    func testAnIconThatIsNotDrawnIsSilenceExceptOnTheLastSpeakersTile() throws {
        let nodes = page(tile(0, "Aoki", icon: open) + tile(1, "Baba", icon: open))
        let wall = icon(size: 28, strokes: [], fill: [160, 140, 120]), bars = icon(size: 28, strokes: [0.2, 0.46, 0.3])
        let quiet = try read(nodes, ["0.0.1": bars, "0.1.1": wall])
        XCTAssertEqual(quiet.speaking, ["Aoki"])
        XCTAssertEqual(quiet.unreadable, [])
        // Meet merges the audio of people in one room and may then show their icon nowhere.
        let covered = page(tile(0, "Aoki", icon: open) + tile(1, "Baba", icon: open + ["kssMZb"]))
        XCTAssertEqual(try read(covered, ["0.0.1": bars, "0.1.1": wall]).unreadable, ["Baba"])
    }

    func testTheTreeAndTheScreenAddUpForDifferentPeople() throws {
        let nodes = page(tile(0, "Aoki", icon: open) + tile(1, "Chiba", indicator: ["DYfzY", "HX2H7", "sxlEM"]))
        let reading = try read(nodes, ["0.0.1": icon(size: 28, strokes: [0.2, 0.46, 0.3])])
        XCTAssertEqual(reading.speaking, ["Chiba", "Aoki"])
        XCTAssertEqual(reading.bySignal[.screen], ["Aoki"])
    }

    func testTheTreeWinsOnATileWhereItCanTell() throws {
        var nodes = page(tile(0, "Aoki", icon: open))
        var indicator = Node(path: "0.0.2")
        (indicator.role, indicator.classes) = ("AXGroup", ["DYfzY", "gjg47c"])
        nodes.append(indicator)
        let reading = try read(nodes, ["0.0.1": icon(size: 28, strokes: [0.2, 0.46, 0.3])])
        XCTAssertEqual(reading.speaking, [])
        XCTAssertEqual(reading.unreadable, [])
    }
}
