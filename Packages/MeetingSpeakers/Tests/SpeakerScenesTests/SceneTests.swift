import Foundation
import MeetModel
import SpeakerCues
import XCTest
@testable import SpeakerScenes

/// The recorded calls, named from the page alone. The whole app, with the voices, runs them in
/// Tests/KikitoriTests/SceneReplayTests.swift.
final class SceneTests: XCTestCase {
    func testScenesAreNamedFromThePage() throws {
        let scenes = try Scene.all()
        XCTAssertFalse(scenes.isEmpty)
        for scene in scenes {
            try Score(scene.linesFromPage(), truth: scene.truth).check(.page, of: scene) { XCTFail($0) }
        }
    }

    func testScenesHoldNothingPersonal() throws {
        for scene in try Scene.all() {
            for file in ["ax.jsonl", "truth.json", "scene.json", "groq.json"] {
                let text = try String(contentsOf: scene.folder.appendingPathComponent(file), encoding: .utf8)
                for pattern in [#"[\w.+-]+@[\w-]+\.\w+"#, "/Users/", "googleusercontent", #"\b(?!xxx-)[a-z]{3}-[a-z]{4}-[a-z]{3}\b"#] {
                    XCTAssertNil(text.range(of: pattern, options: .regularExpression), "\(scene.name)/\(file): \(pattern)")
                }
            }
            for reading in try scene.readings().compactMap(\.reading) {
                let names = reading.tiles.map(\.name)
                XCTAssertTrue(names.allSatisfy { $0.hasPrefix("Participant ") }, "\(scene.name): \(names)")
            }
        }
    }

    func testTheLogKeepsWhatWasSeen() throws {
        func node(_ path: String, _ value: String? = nil) -> Node { var n = Node(path: path); n.role = "AXGroup"; n.value = value; return n }
        let page = { (nodes: [Node]) in PageView(url: "https://meet.google.com/x", labels: [], isVisible: true, nodes: nodes) }
        let small = PageView(url: "about:blank", labels: [Scene.host], isVisible: true, nodes: [node("", "small")])
        let hidden = PageView(url: "https://meet.google.com/x", labels: [], isVisible: false, nodes: [])
        let looks: [[PageView]] = [[page([node(""), node("0", "a"), node("1")])], [page([node(""), node("0", "b")])], [hidden, small], [],
                                   [page([node(""), node("0", "c"), node("1")]), small]]
        let read = try ViewLog.read(ViewLog.write(looks.enumerated().map { (Double($0.offset), $0.element) }))
        XCTAssertEqual(read.map { $0.views.map { v in v.nodes.sorted { $0.path < $1.path } } }, looks.map { $0.map(\.nodes) })
        XCTAssertEqual(read.map { $0.views.map(\.isVisible) }, looks.map { $0.map(\.isVisible) })
    }

    func testTheLogKeepsThePictures() throws {
        let picture = { (shade: UInt8) in Pixels(width: 2, height: 1, rgb: [shade, 1, 2, 3, 4, 255])! }
        let looks: [[String: Pixels]] = [["0": picture(1), "1": picture(1)], ["0": picture(1), "1": picture(2)], ["0": picture(1)], [:], ["1": picture(2)]]
        let data = try ViewLog.write(looks.enumerated().map { i, pictures in
            (Double(i), [PageView(url: "https://meet.google.com/x", labels: [], isVisible: true, nodes: [Node(path: "")], pictures: pictures)])
        })
        XCTAssertEqual(try ViewLog.read(data).map { $0.views[0].pictures }, looks)
    }

    func testTheScoreCountsCharacters() {
        let truth = [Scene.Turn(start: 0, end: 2, who: "A", text: ""), Scene.Turn(start: 3, end: 5, who: "B", text: "")]
        func line(_ name: String?, _ start: Double, _ end: Double, _ text: String) -> NamedLine {
            NamedLine(name: name, line: TimedText(text: text, start: start, end: end))
        }
        let score = Score([line("A", 0, 2, "ああ、ああ。"), line("A", 3, 5, "いい"), line(nil, 3, 5, "うう")], truth: truth)
        XCTAssertEqual([score.right, score.wrong, score.unnamed], [4, 2, 2])
        XCTAssertNil(score.problem(.init(right: 0.5, wrong: 0.25)))
        XCTAssertNotNil(score.problem(.init(right: 0.6, wrong: 0.25)))
        XCTAssertNotNil(score.problem(.init(right: 0.5, wrong: 0.2)))
        XCTAssertNotNil(Score([], truth: truth).problem(.init(right: 0, wrong: 1)), "nothing heard is no pass")
    }
}
