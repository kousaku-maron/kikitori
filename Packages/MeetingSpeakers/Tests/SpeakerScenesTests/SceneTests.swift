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

    /// A is muted in all of them but for one line in `turns`, and in `small-window` nobody can see it for a while.
    func testScenesShowWhenTheUserWasMuted() throws {
        let gaps: [String: Range<Double>] = ["turns": 20.614 - MuteTracker.unmuteLag..<28.02 - MuteTracker.muteLag,
                                             "small-window": 35.8 - MuteTracker.unmuteLag..<52.2]
        for scene in try Scene.all() {
            let found = try scene.mutedTime().stretches
            let gap = gaps[scene.name]
            XCTAssertEqual(found.count, gap == nil ? 1 : 2, "\(scene.name): \(found)")
            XCTAssertEqual(found.first?.lowerBound ?? 9, 0.2, accuracy: 0.1, scene.name)
            XCTAssertEqual(found.last?.upperBound, .infinity, scene.name)
            if let gap, found.count == 2 {
                XCTAssertEqual(found[0].upperBound, gap.lowerBound, accuracy: 0.25, scene.name)
                XCTAssertEqual(found[1].lowerBound, gap.upperBound, accuracy: 0.25, scene.name)
            }
        }
    }

    /// Recorded calls in which the user switched the microphone, checked against when they did: no word
    /// is lost while it is on, except just before muting, and none gets through while it is off.
    func testRecordedSwitchesOfTheMicrophone() throws {
        let scenes = try MicScene.all()
        XCTAssertGreaterThan(scenes.count, 5)
        // A look takes this long, so one that began before a switch may already show it.
        let look = 0.2
        for scene in scenes {
            let muted = try scene.mutedTime()
            // The first reading of a window is not believed yet.
            let starts = [MicScene.Switch(time: 0.4, muted: !scene.switches[0].muted)] + scene.switches
            for (change, end) in zip(starts, scene.switches.map(\.time) + [scene.seconds]) {
                let sure = end - (change.muted ? MuteTracker.unmuteLag : MuteTracker.muteLag + look)
                for t in stride(from: change.time, to: sure, by: 0.05) {
                    XCTAssertEqual(muted.stretches.contains { $0.contains(t) }, change.muted, "\(scene.name) at \(t)")
                }
            }
        }
    }

    /// Real calls of three people, and of the user alone: silent people count, and neither the heading of
    /// a group of voices nor a shared screen does.
    func testRecordedCallsShowWhoWasThere() throws {
        func call(_ looks: [(time: Double, readings: [Reading])]) -> RecordedCall {
            var call = RecordedCall()
            for look in looks { call.look(look.readings) }
            return call
        }
        for scene in try Scene.all() {
            let found = call(try Scene.looks(in: scene.folder))
            XCTAssertEqual(found.title, "kikitori 話者判定テスト（Meet）", scene.name)
            XCTAssertEqual(found.people.sorted(), ["Participant A", "Participant B", "Participant C"], scene.name)
        }
        for scene in try MicScene.all() { XCTAssertEqual(call(try scene.looks()).people, ["Participant A"], scene.name) }
    }

    func testScenesHoldNothingPersonal() throws {
        // With one letter before the @, because a run of them would try every start within a picture of
        // the log. Not `String.range(of:options:)`, which is slow on texts of this size.
        let patterns = try [#"[\w.+-]@[\w-]+\.\w+"#, "/Users/", "googleusercontent", #"\b(?!xxx-)[a-z]{3}-[a-z]{4}-[a-z]{3}\b"#].map { try NSRegularExpression(pattern: $0) }
        for (text, count) in [("a robin@example.com b", 1), ("/Users/x", 1), ("abc-defg-hij", 1), ("xxx-xxxx-xxx", 0)] {
            XCTAssertEqual(patterns.filter { $0.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil }.count, count, text)
        }
        for scene in try Scene.all() {
            for file in ["ax.jsonl", "truth.json", "scene.json", "haas.json"] {
                let text = try String(contentsOf: scene.folder.appendingPathComponent(file), encoding: .utf8)
                for pattern in patterns {
                    XCTAssertNil(pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), "\(scene.name)/\(file): \(pattern.pattern)")
                }
            }
            for reading in try scene.readings().compactMap(\.reading) {
                let names = reading.tiles.map(\.name)
                XCTAssertTrue(names.allSatisfy { $0.hasPrefix("Participant ") }, "\(scene.name): \(names)")
            }
        }
    }

    /// Undoes the mask with made-up names: a recording of the same call, as Meet showed it.
    func testRecordingWritesNoNames() throws {
        let people = ["A": "高橋 ナオ", "B": "Robin Nakano", "C": "参加者の ミキ"]
        func named(_ text: String) -> String { people.reduce(text) { $0.replacingOccurrences(of: "Participant \($1.key)", with: $1.value) } }
        for scene in try Scene.all() {
            // Every fifth look, one a second, to keep this short.
            let seen = try ViewLog.read(Data(contentsOf: scene.folder.appendingPathComponent("ax.jsonl"))).enumerated()
                .filter { $0.offset % 5 == 0 }.map(\.element)
            let real = seen.map { look in
                (time: look.time, views: look.views.map { view in
                    var view = view
                    if view.url != "about:blank" { view.url = "https://meet.google.com/abc-defg-hij?authuser=robin.nakano@example.com" }
                    view.labels.append("Robin Nakano - Dia")
                    for i in view.nodes.indices {
                        for key in [\Node.title, \.desc, \.value, \.help] { view.nodes[i][keyPath: key] = view.nodes[i][keyPath: key].map(named) }
                    }
                    return view
                })
            }
            if scene.name == "turns" {  // recorded with the people panel open
                XCTAssertEqual(tree(fromAX: real[0].views[0].nodes).flatMap { Meet.extract($0).me }, people["A"], "how record-scene learns who A is")
            }

            var mask = NameMask(people: people, allowed: try .ofRepository())
            let masked = real.map { (time: $0.time, views: mask.mask($0.views)) }
            XCTAssertEqual(mask.hiddenAt, [], scene.name)
            for (masked, seen) in zip(masked, seen) {
                XCTAssertEqual(masked.views.map(\.nodes), seen.views.map(\.nodes), scene.name)
                XCTAssertEqual(masked.views.map(\.pictures), seen.views.map(\.pictures), scene.name)
                XCTAssertEqual(Reading.believed(in: masked.views, host: Scene.host), Reading.believed(in: seen.views, host: Scene.host), scene.name)
            }
            let written = String(decoding: try ViewLog.write(masked), as: UTF8.self)
            for name in Array(people.values) + ["Robin", "abc-defg-hij", "example.com"] { XCTAssertFalse(written.contains(name), scene.name) }
        }
    }

    func testTheMaskHidesWhatItDoesNotKnow() throws {
        func node(_ path: String, _ value: String, classes: [String]? = nil) -> Node {
            var node = Node(path: path)
            (node.role, node.value, node.classes, node.domId) = ("AXStaticText", value, classes, "id of 高橋")
            return node
        }
        var leave = Node(path: "0")
        (leave.role, leave.title) = ("AXButton", "通話から退出")
        var group = Node(path: "1")
        (group.role, group.classes) = ("AXGroup", ["oZRSLe", "高橋"])
        let nodes = [Node(path: ""), leave, group, node("1.0", "高橋 ナオ"), node("2", "高橋 ナオ さんが参加しました"), node("3", "Sam さんが参加しました"),
                     node("4", "高橋です。よろしくお願いします"), node("5", "Meet - 高橋 ナオとの面談"), node("6", "+81 90-0000-0000"), node("7", "Sam"), node("8", "19:46")]
        var mask = NameMask(allowed: try .ofRepository())
        let masked = mask.mask([PageView(url: nil, labels: [], isVisible: true, nodes: nodes)])[0].nodes
        XCTAssertEqual(masked.dropFirst(3).map(\.value), ["Participant A", "Participant A さんが参加しました", "Participant B さんが参加しました",
                                                         AllowedTexts.hidden, AllowedTexts.hidden, AllowedTexts.hidden, "Participant B", "19:46"])
        XCTAssertEqual(masked[2].classes, ["oZRSLe"])
        XCTAssertTrue(masked.allSatisfy { $0.domId == nil })
        XCTAssertEqual(mask.hiddenAt, ["AXStaticText at 4", "AXStaticText at 5", "AXStaticText at 6"])
        XCTAssertEqual(mask.mask([PageView(url: nil, labels: [], isVisible: true, nodes: masked)])[0].nodes, masked, "masking again changes nothing")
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
