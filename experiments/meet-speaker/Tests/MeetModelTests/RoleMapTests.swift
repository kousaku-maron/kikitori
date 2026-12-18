import XCTest
@testable import MeetModel

/// The same element must get the same role from CDP and from macOS AX, so one set of rules reads
/// both. Pairs follow Chromium's role mapping for macOS (ui/accessibility/platform); the macOS side
/// is not yet checked against a live Meet tab except where noted.
final class RoleMapTests: XCTestCase {
    struct Pair { var cdp: String; var ax: String; var subrole: String?; var role: Role }

    let pairs: [Pair] = [
        Pair(cdp: "RootWebArea", ax: "AXWebArea", subrole: nil, role: .document),          // seen live (anarlog)
        Pair(cdp: "generic", ax: "AXGroup", subrole: nil, role: .group),                    // seen live (anarlog)
        Pair(cdp: "StaticText", ax: "AXStaticText", subrole: nil, role: .text),             // seen live (anarlog)
        Pair(cdp: "button", ax: "AXButton", subrole: nil, role: .button),                   // seen live (anarlog)
        Pair(cdp: "toggleButton", ax: "AXCheckBox", subrole: "AXToggle", role: .button),
        Pair(cdp: "list", ax: "AXList", subrole: "AXContentList", role: .list),             // seen live (anarlog)
        Pair(cdp: "listitem", ax: "AXGroup", subrole: nil, role: .group),                   // seen live (anarlog)
        Pair(cdp: "img", ax: "AXImage", subrole: nil, role: .image),
        Pair(cdp: "heading", ax: "AXHeading", subrole: nil, role: .heading),
        Pair(cdp: "toolbar", ax: "AXToolbar", subrole: nil, role: .toolbar),
        Pair(cdp: "main", ax: "AXGroup", subrole: "AXLandmarkMain", role: .region),
        Pair(cdp: "complementary", ax: "AXGroup", subrole: "AXLandmarkComplementary", role: .region),
        Pair(cdp: "region", ax: "AXGroup", subrole: "AXLandmarkRegion", role: .region),
        Pair(cdp: "dialog", ax: "AXGroup", subrole: "AXApplicationDialog", role: .region),
    ]

    func testCDPAndMacAXGiveTheSameRole() {
        for p in pairs {
            XCTAssertEqual(Role(cdp: p.cdp), p.role, "CDP \(p.cdp)")
            XCTAssertEqual(Role(ax: p.ax, subrole: p.subrole), p.role, "AX \(p.ax)/\(p.subrole ?? "-")")
        }
    }

    func testEveryRoleHasAPair() {
        let covered = Set(pairs.map(\.role))
        for role in Role.allCases where role != .other {
            XCTAssertTrue(covered.contains(role), "\(role) has no CDP/AX pair")
        }
    }
}
