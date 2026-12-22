import Foundation
import XCTest
@testable import MeetModel

final class CallDetailsTests: XCTestCase {
    private func text(_ text: String) -> TreeNode { TreeNode(role: .text, name: text) }
    private func button(_ name: String, _ children: [TreeNode] = []) -> TreeNode { TreeNode(role: .button, name: name, children: children) }
    private func tile(_ children: TreeNode...) -> TreeNode { TreeNode(role: .group, classes: ["oZRSLe"], children: children) }
    private func row(_ name: String, _ children: TreeNode...) -> TreeNode {
        TreeNode(role: .group, name: name, children: [text(name)] + children)
    }
    private func panel(_ section: String?, list: String = "参加者", _ rows: [TreeNode]) -> TreeNode {
        TreeNode(role: .region, name: section, children: [TreeNode(role: .list, name: list, children: rows)])
    }

    private func read(tab: String? = nil, heading: String? = nil, inCall: Bool = true, in place: Place = .page, _ parts: [TreeNode] = []) -> Reading {
        var children = parts
        if let heading { children.append(TreeNode(role: .heading, name: heading)) }
        if inCall { children.append(button("通話から退出")) }
        return Meet.extract(TreeNode(role: .document, name: tab, children: children), in: place)
    }

    func testTheTitleOfTheEventIsReadInACall() {
        for title in ["週次定例", "Weekly sync", "Q4 - 計画 (2/3)", "2027年の計画", "12/22 定例"] {
            for tab in ["Meet - \(title)", "Meet – \(title)", "Meet — \(title)"] {
                XCTAssertEqual(read(tab: tab, heading: title).title, title)
            }
        }
        XCTAssertEqual(read(tab: "Meet -  週次定例\u{a0}", heading: "週次定例").title, "週次定例")
    }

    func testACallWithoutAnEventHasNoTitle() {
        for name in ["abc-defg-hij", "ABC-defg-hij", "23:46", "2026/12/22 23:46", "12月22日（火） 午後11:46", "Dec 22, 2026 at 11:46 PM", "Tuesday, December 22",
                     "(No title)", "（タイトルなし）", "Google Meet", ""] {
            XCTAssertNil(read(tab: "Meet - \(name)", heading: name).title, name)
        }
    }

    func testTheWordsOfMeetAreNoTitle() {
        // The tab and the page do not agree, or the user is not in the call.
        XCTAssertNil(read(tab: "Meet - 週次定例", heading: "別のウィンドウで Meet 通話を開いています").title)
        XCTAssertNil(read(tab: "Google Meet", heading: "通話から退出しました").title)
        XCTAssertNil(read(tab: "通話から退出しました", heading: "通話から退出しました").title)
        XCTAssertNil(read(tab: "Meet - 週次定例", heading: "週次定例", inCall: false).title, "the page before joining")
        XCTAssertNil(read(tab: nil, heading: "週次定例").title)
        XCTAssertNil(read(tab: "Meet - 週次定例", heading: "週次定例", in: .miniWindow).title)
    }

    func testTheRowsOfThePeoplePanelArePeopleOnlyInTheCall() {
        let more = button("その他の操作")
        let rows = [row("Alice", text("（あなた）"), more), row("音声を統合済み"), row("Bob", more), row("Alice", text("プレゼンテーション"), more)]
        XCTAssertEqual(read([panel("協力者 3", rows)]).people, ["Alice", "Bob"])
        XCTAssertEqual(read([panel("Contributors 3", list: "Participants", rows)]).people, ["Alice", "Bob"])
        XCTAssertEqual(read([panel("招待済み 1", [row("Carol", more)])]).people, [], "invited, and not in the call")
        XCTAssertEqual(read([panel(nil, [row("Carol", more)])]).people, [])
        XCTAssertEqual(read(inCall: false, [panel("協力者 3", rows)]).people, [])
    }

    func testATileIsAPersonUnlessItIsAScreenOrStandsForMany() {
        let shared = tile(button("プレゼンテーションの音声をミュート", [text("Alice")]), button("固定"))
        XCTAssertEqual(read([tile(button("固定"), text("Alice")), shared, tile(text("Bob"))]).people, ["Alice", "Bob"])
        for screen in ["Bob（プレゼンテーション）", "Bob さんの画面共有", "Bob (Presentation)", "You are presenting", "Bob's presentation"] {
            XCTAssertEqual(read([tile(text("Alice")), tile(text(screen))]).people, ["Alice"], screen)
        }
        XCTAssertEqual(read([tile(text("Alice")), tile(text("Carol"), text("ほか 3 人"))]).people, ["Alice"])
        XCTAssertEqual(read([tile(text("Alice")), tile(text("あなた")), tile(text("+81 90-0000"))]).people, ["Alice"])
        XCTAssertEqual(read([tile(text("Room 5F (8)"))]).people, ["Room 5F (8)"], "a meeting room looks like anybody")
        XCTAssertEqual(read([tile(text("Alice")), tile(text("Alice"))]).people, ["Alice"], "on two devices")
    }

    func testWithoutTheClassOfTilesOnlyTheirButtonsNamePeople() {
        let named = { (name: String) in TreeNode(role: .group, children: [self.text("x"), self.button("More options for \(name)")]) }
        XCTAssertEqual(read([named("Alice"), named("Bob")]).people, ["Alice", "Bob"])
        let indicator = { (name: String) in TreeNode(role: .group, children: [self.text(name), TreeNode(role: .group, classes: ["DYfzY"])]) }
        let guess = read([indicator("Alice"), indicator("Bob")])
        XCTAssertEqual(guess.participants, ["Alice", "Bob"])
        XCTAssertEqual(guess.people, [])
    }

    func testTheAddressTellsCallsApart() {
        XCTAssertEqual(Meet.call(at: "https://meet.google.com/abc-defg-hij?authuser=1"), "abc-defg-hij")
        XCTAssertEqual(Meet.call(at: "https://meet.google.com/abc-defg-hij"), Meet.call(at: "https://meet.google.com/abc-defg-hij?pli=1#x"))
        XCTAssertEqual(Meet.call(at: "https://meet.google.com/lookup/team"), "lookup/team")
        for none in ["https://meet.google.com/", "https://meet.google.com", "about:blank", nil] { XCTAssertNil(Meet.call(at: none)) }
        let root = Node(path: "")
        let views = [PageView(url: "https://meet.google.com/abc-defg-hij", labels: [], isVisible: true, nodes: [root]),
                     PageView(url: "about:blank", labels: ["meet.google.com"], isVisible: true, nodes: [root])]
        XCTAssertEqual(Reading.seen(in: views, host: "meet.google.com").map(\.call), ["abc-defg-hij", nil])
    }

    /// Real pages of Dia in Japanese.
    func testRealPages() throws {
        let folder = try XCTUnwrap(Bundle.module.url(forResource: "Fixtures", withExtension: nil)).appendingPathComponent("real-ax")
        struct Page: Decodable { var nodes: [Node] }
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "json" }
        XCTAssertGreaterThanOrEqual(files.count, 7)
        for file in files {
            let page = try JSONDecoder().decode(Page.self, from: Data(contentsOf: file))
            let reading = Meet.extract(try XCTUnwrap(tree(fromAX: page.nodes)))
            XCTAssertEqual(reading.title, "kikitori 話者判定テスト（Meet）", file.lastPathComponent)
            XCTAssertEqual(reading.people.sorted(), ["Participant A", "Participant B"], file.lastPathComponent)
        }
    }
}
