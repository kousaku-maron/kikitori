import XCTest
@testable import MeetingCore

final class AppEditionTests: XCTestCase {
    func testOnlyTheReleasedIdentifierIsTheReleasedApp() {
        XCTAssertEqual(AppEdition(bundleIdentifier: "app.kikitori"), .release)
        XCTAssertEqual(AppEdition(bundleIdentifier: "app.kikitori.dev"), .development)
        XCTAssertEqual(AppEdition(bundleIdentifier: "com.apple.dt.xctest.tool"), .development)
        XCTAssertEqual(AppEdition(bundleIdentifier: nil), .development)
    }

    func testTheTwoAppsShareNoPlaceAndNoKeychainItem() {
        func places(_ edition: AppEdition) -> Set<String> {
            [edition.dataDirectory.path, edition.cacheDirectory.path, edition.temporaryDirectory.path, edition.r2KeychainService, edition.webhookKeychainService]
        }
        XCTAssertEqual(places(.release).count, 5)
        XCTAssertTrue(places(.release).isDisjoint(with: places(.development)))
    }

    /// Installed copies already keep their meetings and keys there.
    func testTheReleasedAppKeepsItsPlaces() {
        #if os(macOS)
        XCTAssertTrue(AppEdition.release.dataDirectory.path.hasSuffix("/Library/Application Support/kikitori"))
        #endif
        XCTAssertEqual(AppEdition.release.r2KeychainService, "app.kikitori.r2")
        XCTAssertTrue(AppEdition.release.updatesItself)
    }

    func testTestsNeverSeeTheReleasedAppsMeetings() {
        XCTAssertTrue(MeetingStore.meetingsRoot.path.hasSuffix("/kikitori-dev/meetings"))
        XCTAssertEqual(MeetingFolderStore.defaultDirectory.lastPathComponent, "kikitori-dev")
        XCTAssertFalse(AppEdition.current.updatesItself)
    }
}
