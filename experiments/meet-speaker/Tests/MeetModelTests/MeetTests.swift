import Foundation
import XCTest
@testable import MeetModel

final class MeetTests: XCTestCase {
    /// Snapshots of fixture/meet.html taken through CDP. MEET_CDP_SNAPSHOTS points at a directory of
    /// fresh ones (CI captures them on Linux); otherwise the committed fixtures are used.
    func snapshots() throws -> [(String, CDPSnapshot)] {
        let dir: URL
        if let env = ProcessInfo.processInfo.environment["MEET_CDP_SNAPSHOTS"], !env.isEmpty {
            dir = URL(fileURLWithPath: env)
        } else {
            dir = try XCTUnwrap(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
        }
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        return try files.map { ($0.lastPathComponent, try JSONDecoder().decode(CDPSnapshot.self, from: Data(contentsOf: $0))) }
    }

    func testCDPSnapshotsGiveTheNamesAndSpeakersThePageShows() throws {
        let all = try snapshots()
        XCTAssertGreaterThanOrEqual(all.count, 7)
        for (file, snap) in all {
            let expected = try XCTUnwrap(snap.expected, file)
            let reading = Meet.extract(try XCTUnwrap(snap.tree(), file))
            XCTAssertEqual(reading.participants.sorted(), expected.participants, file)
            XCTAssertEqual(reading.speaking.sorted(), expected.speaking, file)
        }
    }

    func testAccessibleSpeakingTextWinsOverClasses() {
        // The indicator classes say Alice is silent, but the tile's description says she is speaking.
        let tile = { (name: String, description: String?) in
            TreeNode(role: .group, description: description, children: [
                TreeNode(role: .group, classes: ["IisKdb", "gjg47c"]),
                TreeNode(role: .button, name: "More options for \(name)"),
            ])
        }
        let page = TreeNode(role: .document, children: [tile("Alice", "Alice is speaking"), tile("Bob", nil)])
        XCTAssertEqual(Meet.extract(page), Reading(participants: ["Alice", "Bob"], speaking: ["Alice"]))
    }

    func testJapaneseLabels() {
        let tile = { (name: String, silent: Bool) in
            TreeNode(role: .group, children: [
                TreeNode(role: .group, classes: silent ? ["IisKdb", "gjg47c"] : ["IisKdb"]),
                TreeNode(role: .button, name: "\(name) のその他の操作"),
            ])
        }
        let page = TreeNode(role: .document, children: [tile("山田 花子", false), tile("佐藤 太郎", true)])
        XCTAssertEqual(Meet.extract(page), Reading(participants: ["山田 花子", "佐藤 太郎"], speaking: ["山田 花子"]))
    }

    func testASingleTileStillCounts() {
        let page = TreeNode(role: .document, children: [
            TreeNode(role: .group, classes: ["IisKdb"]),
            TreeNode(role: .button, name: "Pin Alice to your main screen"),
        ])
        XCTAssertEqual(Meet.extract(page), Reading(participants: ["Alice"], speaking: ["Alice"]))
    }

    /// The macOS path: a flat AX node list as Chromium exposes it on macOS (aria-label in
    /// AXDescription, text in AXValue, classes in AXDOMClassList) gives the same reading.
    func testMacAXNodesBuildTheSameTree() {
        func node(_ path: String, _ role: String, subrole: String? = nil, desc: String? = nil, value: String? = nil, classes: [String]? = nil) -> Node {
            var n = Node(path: path)
            n.role = role; n.subrole = subrole; n.desc = desc; n.value = value; n.classes = classes
            return n
        }
        let flat = [
            node("", "AXWebArea"),
            node("0", "AXGroup", classes: ["tile"]),
            node("0.0", "AXGroup", classes: ["IisKdb"]),
            node("0.1", "AXStaticText", value: "Alice Example"),
            node("0.2", "AXButton", desc: "More options for Alice Example"),
            node("1", "AXGroup", classes: ["tile"]),
            node("1.0", "AXGroup", classes: ["IisKdb", "gjg47c"]),
            node("1.1", "AXStaticText", value: "Bob Example"),
            node("1.2", "AXButton", desc: "More options for Bob Example"),
        ].shuffled()
        let t = tree(fromAX: flat)
        XCTAssertEqual(t?.children.first?.text, "Alice Example")
        XCTAssertEqual(t.map { Meet.extract($0) }, Reading(participants: ["Alice Example", "Bob Example"], speaking: ["Alice Example"]))
    }

    func testCDPIgnoredNodesKeepTheirChildrenAndDropInlineText() throws {
        let json = """
        {"axNodes":[
          {"nodeId":"1","role":{"value":"RootWebArea"},"childIds":["2"]},
          {"nodeId":"2","parentId":"1","ignored":true,"role":{"value":"none"},"childIds":["3"],"backendDOMNodeId":7},
          {"nodeId":"3","parentId":"2","role":{"value":"StaticText"},"name":{"value":"hi"},"childIds":["4"]},
          {"nodeId":"4","parentId":"3","role":{"value":"InlineTextBox"},"name":{"value":"hi"}}
        ],"classes":{"7":["a","b"]}}
        """
        let snap = try JSONDecoder().decode(CDPSnapshot.self, from: Data(json.utf8))
        XCTAssertEqual(snap.tree(), TreeNode(role: .document, children: [
            TreeNode(role: .group, classes: ["a", "b"], children: [TreeNode(role: .text, name: "hi")]),
        ]))
    }
}
