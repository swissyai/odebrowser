import AppKit
import Foundation
import XCTest

@testable import Ode

/// The guard set behind pointer-driven Split View focus.
///
/// The tracking area and the event monitor that feed it are AppKit machinery no
/// test can drive, which is exactly why the decision they consult is a pure
/// function. These tests are the contract for when focus is allowed to move.
final class BrowserSplitFocusTests: XCTestCase {

    /// Focus is selection, and the selection observer resigns address focus, so
    /// a pointer drifting across a card while someone types a URL would discard
    /// what they had typed.
    func testHoverNeverInterruptsAddressBarTyping() {
        XCTAssertFalse(
            BrowserSplitPageSurface.focusesOnHover(
                followsMouse: true,
                isCardFocused: false,
                isAddressEditing: true,
                isDraggingSidebarItem: false,
                isCarryingCard: false,
                isCommandPalettePresented: false
            )
        )
    }

    func testHoverStandsAsideForADragInFlightAndForTheCommandPalette() {
        XCTAssertFalse(
            BrowserSplitPageSurface.focusesOnHover(
                followsMouse: true,
                isCardFocused: false,
                isAddressEditing: false,
                isDraggingSidebarItem: true,
                isCarryingCard: false,
                isCommandPalettePresented: false
            )
        )
        XCTAssertFalse(
            BrowserSplitPageSurface.focusesOnHover(
                followsMouse: true,
                isCardFocused: false,
                isAddressEditing: false,
                isDraggingSidebarItem: false,
                isCarryingCard: false,
                isCommandPalettePresented: true
            )
        )
    }

    /// A carried card crosses every neighbour on its way to a new slot, and the
    /// card somebody is holding already took focus at the pickup. Focus arriving
    /// at each column it passes over would reselect the split several times per
    /// gesture.
    func testHoverStandsAsideForACardBeingCarried() {
        XCTAssertFalse(
            BrowserSplitPageSurface.focusesOnHover(
                followsMouse: true,
                isCardFocused: false,
                isAddressEditing: false,
                isDraggingSidebarItem: false,
                isCarryingCard: true,
                isCommandPalettePresented: false
            )
        )
        XCTAssertFalse(
            BrowserSplitPageSurface.focusesOnClick(
                isCardFocused: false,
                isDraggingSidebarItem: false,
                isCarryingCard: true,
                isCommandPalettePresented: false
            )
        )
    }

    /// Click-to-focus is how Split View works rather than a behaviour to opt
    /// into, so the preference has no say in it — it is not even an input.
    func testClickFocusesAnUnfocusedCardRegardlessOfTheHoverSetting() {
        XCTAssertTrue(
            BrowserSplitPageSurface.focusesOnClick(
                isCardFocused: false,
                isDraggingSidebarItem: false,
                isCarryingCard: false,
                isCommandPalettePresented: false
            )
        )
    }

    /// A deliberate click into a card is a decision to leave the address field,
    /// which is why address editing is not a click guard the way it is a hover
    /// guard.
    func testClickIsRefusedOnlyByFocusADragOrThePalette() {
        XCTAssertFalse(
            BrowserSplitPageSurface.focusesOnClick(
                isCardFocused: true,
                isDraggingSidebarItem: false,
                isCarryingCard: false,
                isCommandPalettePresented: false
            )
        )
        XCTAssertFalse(
            BrowserSplitPageSurface.focusesOnClick(
                isCardFocused: false,
                isDraggingSidebarItem: true,
                isCarryingCard: false,
                isCommandPalettePresented: false
            )
        )
        XCTAssertFalse(
            BrowserSplitPageSurface.focusesOnClick(
                isCardFocused: false,
                isDraggingSidebarItem: false,
                isCarryingCard: false,
                isCommandPalettePresented: true
            )
        )
    }

    // MARK: - Split View Focus Cycling

    @MainActor
    func testControlShiftBracketsResolveSplitFocusCommandsUntilOverridden() throws {
        let store = BrowserShortcutStore()
        let prevUnshifted = try bracketEvent("[")
        let prevShifted = try bracketEvent("{")
        let nextUnshifted = try bracketEvent("]")
        let nextShifted = try bracketEvent("}")

        XCTAssertEqual(store.command(for: prevUnshifted, isEnabled: { _ in true }), .focusPreviousSplitCard)
        XCTAssertEqual(store.command(for: prevShifted, isEnabled: { _ in true }), .focusPreviousSplitCard)
        XCTAssertEqual(store.command(for: nextUnshifted, isEnabled: { _ in true }), .focusNextSplitCard)
        XCTAssertEqual(store.command(for: nextShifted, isEnabled: { _ in true }), .focusNextSplitCard)

        XCTAssertNil(store.command(for: prevShifted, isEnabled: { _ in false }))
        XCTAssertNil(store.command(for: nextShifted, isEnabled: { _ in false }))

        let overrideShortcut = BrowserShortcut(key: .character("["), modifiers: [.control, .shift])
        XCTAssertTrue(store.assign(overrideShortcut, to: .newTab) is BrowserShortcutAssigned)
        XCTAssertEqual(store.command(for: prevUnshifted, isEnabled: { _ in true }), .newTab)
    }

    @MainActor
    func testFocusAdjacentSplitCardCyclesAcrossTwoAndThreePanesWrappingAtBothEnds() {
        let group = UUID()
        let first = makeSplitTab("First", group: group)
        let second = makeSplitTab("Second", group: group)
        let space = SpaceState.Seed(
            name: "Work",
            symbol: "briefcase.fill",
            accent: .indigo,
            folders: [],
            tabs: [first, second]
        )
        let browser = BrowserStore(
            seed: SessionState.Seed(spaces: [space]),
            showing: space.id,
            tabs: [space.id: first.id]
        )
        let pages = BrowserPagePool(browser: browser)
        let actions = BrowserCommandActions(browser: browser, pages: pages, chrome: BrowserChromeState(), windows: nil)

        actions.focusAdjacentSplitCard(offset: 1)
        XCTAssertEqual(browser.shownTab?.id, second.id)
        actions.focusAdjacentSplitCard(offset: 1)
        XCTAssertEqual(browser.shownTab?.id, first.id)
        actions.focusAdjacentSplitCard(offset: -1)
        XCTAssertEqual(browser.shownTab?.id, second.id)

        let third = makeSplitTab("Third", group: group)
        let threePaneSpace = SpaceState.Seed(
            name: "Work",
            symbol: "briefcase.fill",
            accent: .indigo,
            folders: [],
            tabs: [first, second, third]
        )
        let threePaneBrowser = BrowserStore(
            seed: SessionState.Seed(spaces: [threePaneSpace]),
            showing: threePaneSpace.id,
            tabs: [threePaneSpace.id: first.id]
        )
        let threePaneActions = BrowserCommandActions(
            browser: threePaneBrowser,
            pages: BrowserPagePool(browser: threePaneBrowser),
            chrome: BrowserChromeState(),
            windows: nil
        )

        threePaneActions.focusAdjacentSplitCard(offset: 1)
        XCTAssertEqual(threePaneBrowser.shownTab?.id, second.id)
        threePaneActions.focusAdjacentSplitCard(offset: 1)
        XCTAssertEqual(threePaneBrowser.shownTab?.id, third.id)
        threePaneActions.focusAdjacentSplitCard(offset: 1)
        XCTAssertEqual(threePaneBrowser.shownTab?.id, first.id)
        threePaneActions.focusAdjacentSplitCard(offset: -1)
        XCTAssertEqual(threePaneBrowser.shownTab?.id, third.id)
    }

    private func bracketEvent(_ character: String) throws -> NSEvent {
        try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.control, .shift],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: character,
                charactersIgnoringModifiers: character,
                isARepeat: false,
                keyCode: character == "[" || character == "{" ? 33 : 30
            )
        )
    }

    private func makeSplitTab(_ title: String, group: UUID) -> TabState.Seed {
        TabState.Seed(
            title: title,
            url: URL(string: "https://example.com/\(title.lowercased())"),
            placement: .current,
            folderID: nil,
            splitGroupID: group,
            lastActivatedAt: Date(timeIntervalSince1970: 0)
        )
    }
}

/// The registry that turns a mouse-down location into the card it landed in.
@MainActor
final class BrowserSplitCardFrameRegistryTests: XCTestCase {

    func testACardThatLeavesTheRowStopsClaimingItsOldFrame() {
        let registry = BrowserSplitCardFrameRegistry()
        let tabID = UUID()
        registry.register(CGRect(x: 0, y: 0, width: 400, height: 600), for: tabID)

        registry.removeFrame(for: tabID)

        XCTAssertNil(registry.frame(for: tabID))
        XCTAssertNil(registry.tabID(containing: CGPoint(x: 12, y: 40)))
    }
}
