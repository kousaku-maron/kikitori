import Foundation
import XCTest
@testable import MeetModel

final class MeetTests: XCTestCase {
    /// CDP snapshots under Fixtures/ (synthetic/ now, real/ once real Meet captures exist).
    /// MEET_CDP_SNAPSHOTS points at a directory of fresh ones instead (CI captures them on Linux).
    func snapshots() throws -> [(String, CDPSnapshot)] {
        let dir: URL
        if let env = ProcessInfo.processInfo.environment["MEET_CDP_SNAPSHOTS"], !env.isEmpty {
            dir = URL(fileURLWithPath: env)
        } else {
            dir = try XCTUnwrap(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
        }
        let files = (FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
            .filter { $0.pathExtension == "json" && !$0.path.contains("/real-ax/") && !$0.path.contains("/ax-windows/") }
            .sorted { $0.path < $1.path }
        return try files.map { ($0.lastPathComponent, try JSONDecoder().decode(CDPSnapshot.self, from: Data(contentsOf: $0))) }
    }

    func testCDPSnapshotsGiveWhatThePageShows() throws {
        let all = try snapshots().filter { $0.1.expected != nil }
        XCTAssertGreaterThanOrEqual(all.count, 18)
        for (file, snap) in all {
            let expected = snap.expected!
            let r = Meet.extract(try XCTUnwrap(snap.tree(), file))
            XCTAssertEqual(r.participants.sorted(), expected.participants, file)
            XCTAssertEqual(r.speaking.sorted(), expected.speaking, file)
            XCTAssertEqual(r.me, expected.me, file)
            XCTAssertEqual(r.inCall, expected.inCall ?? false, file)
            // Only the signal the page drew may name anyone; each path is checked on its own.
            for signal in SpeakingSignal.allCases {
                let want = signal == expected.signal ? expected.speaking : []
                XCTAssertEqual(r.bySignal[signal]?.sorted(), want, "\(file) \(signal)")
            }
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
        let r = Meet.extract(page)
        XCTAssertEqual(r.speaking, ["Alice"])
        XCTAssertEqual(r.bySignal[.accessibleText], ["Alice"])
        XCTAssertEqual(r.bySignal[.domClass], [])
    }

    func testJapaneseLabels() {
        let tile = { (name: String, silent: Bool) in
            TreeNode(role: .group, children: [
                TreeNode(role: .group, classes: silent ? ["IisKdb", "gjg47c"] : ["IisKdb"]),
                TreeNode(role: .button, name: "\(name) のその他の操作"),
            ])
        }
        let page = TreeNode(role: .document, children: [tile("山田 花子", false), tile("佐藤 太郎", true)])
        let r = Meet.extract(page)
        XCTAssertEqual(r.participants, ["山田 花子", "佐藤 太郎"])
        XCTAssertEqual(r.speaking, ["山田 花子"])
    }

    func testASingleTileStillCounts() {
        let page = TreeNode(role: .document, children: [
            TreeNode(role: .group, classes: ["IisKdb"]),
            TreeNode(role: .button, name: "Pin Alice to your main screen"),
        ])
        let r = Meet.extract(page)
        XCTAssertEqual(r.participants, ["Alice"])
        XCTAssertEqual(r.speaking, ["Alice"])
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
        XCTAssertEqual(t?.children.first?.texts, ["Alice Example"])
        let r = t.map { Meet.extract($0) }
        XCTAssertEqual(r?.participants, ["Alice Example", "Bob Example"])
        XCTAssertEqual(r?.speaking, ["Alice Example"])
        XCTAssertEqual(r?.bySignal[.frame], [], "macOS AX has no computed style")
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

    /// The people panel as a real Meet showed it to macOS AX (Chrome, English UI, per the public
    /// anarlog tests): an AXList named Participants, one AXGroup row per person named by
    /// AXDescription, with "(You)" as a separate text on the local user's row.
    func testMacPeoplePanelShape() {
        func node(_ path: String, _ role: String, desc: String? = nil, value: String? = nil) -> Node {
            var n = Node(path: path)
            n.role = role; n.desc = desc; n.value = value
            return n
        }
        let flat = [
            node("", "AXWebArea"),
            node("0", "AXList", desc: "Participants"),
            node("0.0", "AXGroup", desc: "Alex"),
            node("0.0.0", "AXStaticText", value: "Alex"),
            node("0.0.1", "AXStaticText", value: "(You)"),
            node("0.0.2", "AXStaticText", value: "Meeting host"),
            node("0.1", "AXGroup", desc: "Sam"),
            node("0.1.0", "AXStaticText", value: "Sam"),
            node("1", "AXGroup", desc: "Call controls"),
            node("1.0", "AXButton", desc: "Leave call"),
        ]
        let r = tree(fromAX: flat).map { Meet.extract($0) }
        XCTAssertEqual(r?.participants, ["Alex", "Sam"])
        XCTAssertEqual(r?.me, "Alex")
        XCTAssertEqual(r?.inCall, true)
        XCTAssertEqual(r?.speaking, [])
    }

    /// Real Meet in Dia via macOS AX (Japanese UI, 2026-12-18), names replaced. One remote
    /// participant (A, the phone) said one syllable; the local user (B) stayed muted.
    func testRealMeetAXSnapshots() throws {
        struct Snap: Decodable { var label: String; var nodes: [Node]; var expected: Expected }
        let dir = try XCTUnwrap(Bundle.module.url(forResource: "Fixtures", withExtension: nil)).appendingPathComponent("real-ax")
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).filter { $0.pathExtension == "json" }
        XCTAssertGreaterThanOrEqual(files.count, 7)
        for f in files {
            let snap = try JSONDecoder().decode(Snap.self, from: Data(contentsOf: f))
            let r = Meet.extract(try XCTUnwrap(tree(fromAX: snap.nodes), snap.label))
            XCTAssertEqual(r.participants.sorted(), snap.expected.participants, snap.label)
            XCTAssertEqual(r.speaking, snap.expected.speaking, snap.label)
            XCTAssertEqual(r.inCall, true, snap.label)
            XCTAssertEqual(r.canTellSpeaking, snap.expected.canTellSpeaking ?? true, snap.label)
            if let me = snap.expected.me { XCTAssertEqual(r.me, me, snap.label) }
            XCTAssertEqual(r.tiles.count, 2, snap.label)
            XCTAssertNotNil(r.tiles.first?.bounds, "macOS AX gives tile bounds for screen analysis")
        }
    }

    /// The real call's own microphone button and tiles: the user (B) is muted, the phone (A) talks.
    func testRealMeetShowsWhoIsMuted() throws {
        struct Snap: Decodable { var nodes: [Node] }
        let dir = try XCTUnwrap(Bundle.module.url(forResource: "Fixtures", withExtension: nil)).appendingPathComponent("real-ax")
        let data = try Data(contentsOf: dir.appendingPathComponent("meet-dia-ja-incall-speaking-053325112.json"))
        let r = Meet.extract(try XCTUnwrap(tree(fromAX: JSONDecoder().decode(Snap.self, from: data).nodes)))
        XCTAssertEqual(r.micMuted, true)
        XCTAssertEqual(r.muted, ["Participant B"])
        XCTAssertEqual(r.unreadable, [])
        XCTAssertFalse(r.hasMorePeople)
        XCTAssertEqual(r.markers.count, 2)
    }

    func testPeopleWithoutATileAreNoticed() {
        for text in ["ほか 3 人", "他2名", "3 others", "+4"] {
            XCTAssertTrue(Meet.extract(TreeNode(role: .document, children: [TreeNode(role: .text, name: text)])).hasMorePeople, text)
        }
        XCTAssertFalse(Meet.extract(TreeNode(role: .document, children: [TreeNode(role: .text, name: "19:47")])).hasMorePeople)
    }

    /// Two people unmuted, one with the camera off (readable) and one with it on (not readable).
    func testUnreadableTileStopsAXFromAnswering() {
        func tile(_ name: String, _ marks: [TreeNode]) -> TreeNode {
            TreeNode(role: .group, classes: ["oZRSLe"], children: [TreeNode(role: .text, name: name)] + marks)
        }
        func call(_ tiles: [TreeNode]) -> TreeNode {
            TreeNode(role: .group, children: tiles + [TreeNode(role: .button, name: "Leave call")])
        }
        let talking = TreeNode(role: .group, classes: ["DYfzY", "cYKTje", "HX2H7", "sxlEM"])
        let muted = TreeNode(role: .group, classes: ["JHK7jb", "Nep7Ue", "FTMc0c"])
        let cameraOn = TreeNode(role: .group, classes: ["JHK7jb", "Nep7Ue"])

        let mixed = call([tile("Alice Example", [talking]), tile("Bob Example", [cameraOn])])
        XCTAssertFalse(Meet.extract(mixed).canTellSpeaking, "Bob may be talking too, so AX must not name Alice")
        XCTAssertEqual(Meet.extract(mixed).unreadable, ["Bob Example"])

        let bobMuted = call([tile("Alice Example", [talking]), tile("Bob Example", [muted])])
        XCTAssertTrue(Meet.extract(bobMuted).canTellSpeaking)
        XCTAssertEqual(Meet.extract(bobMuted).speaking, ["Alice Example"])
        XCTAssertEqual(Meet.extract(bobMuted).muted, ["Bob Example"])
    }
}
