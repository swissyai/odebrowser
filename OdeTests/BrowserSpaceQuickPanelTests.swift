import XCTest

@testable import Ode

/// What a Space's quick panel says before it removes the Space, and when it
/// refuses to.
@MainActor
final class BrowserSpaceQuickPanelTests: XCTestCase {
    func testTheConfirmationSaysWhereTheTabsGoAndWhatIsDeleted() throws {
        let browser = BrowserStore(seed: .preview)
        let space = try XCTUnwrap(
            browser.spaceModels.first { !browser.isSubSpace($0) && browser.groupMembers(of: $0).count == 1 })
        let heir = try XCTUnwrap(BrowserSpaceDeletionPlan.heir(of: space, in: browser))
        XCTAssertNotEqual(heir.id, space.id)
        let said = BrowserSpaceQuickPanelRemoval.explanation(for: space, in: browser)
        XCTAssertTrue(said.contains("Archive of “\(heir.settings.name)”"), said)
        XCTAssertTrue(said.contains("Downloaded files stay"), said)
        XCTAssertNil(BrowserSpaceQuickPanelRemoval.blocker(for: space, in: browser, canErase: true))
    }

    func testTheLastSpaceCannotBeRemovedAndSaysWhy() throws {
        let browser = BrowserStore(seed: .preview)
        let space = try XCTUnwrap(browser.spaceModels.first)
        for other in browser.spaceModels where other.id != space.id { browser.removeSpaceForTesting(other.id) }
        XCTAssertEqual(browser.spaceModels.count, 1)
        XCTAssertEqual(
            BrowserSpaceQuickPanelRemoval.blocker(for: space, in: browser, canErase: true),
            "Ode needs at least one Space.")
    }

    func testAWindowThatCannotEraseDataSendsRemovalToSettings() throws {
        let browser = BrowserStore(seed: .preview)
        let space = try XCTUnwrap(browser.spaceModels.first)
        XCTAssertGreaterThan(browser.spaceModels.count, 1)
        XCTAssertNotNil(BrowserSpaceQuickPanelRemoval.blocker(for: space, in: browser, canErase: false))
    }
}
