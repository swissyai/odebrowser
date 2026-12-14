import AppKit
import Foundation
import XCTest

@testable import Ode

@MainActor
final class BrowserSplitGroupSessionTests: XCTestCase {
    private let mutationDate = Date(timeIntervalSince1970: 1_000)

    // MARK: - Reordering cards inside a run

    // MARK: - "Split with Current Tab" and "Open Link in Split View"

    func testSplitGroupCustomizationPersistsEveryFieldAndFullEmojiCluster()
        throws
    {
        let group = UUID()
        let head = makeTab("Head", group: group)
        let tail = makeTab("Tail", group: group)
        let space = makeSpace(tabs: [head, tail])
        let assignment = BrowserSpaceRuntimeAssignment(space: space)
        let store = makeStore(space: space, selectedTabID: head.id)
        let tint = BrandColor(red: 0.16, green: 0.48, blue: 0.82)
        let emoji = "👨🏽‍💻"

        XCTAssertTrue(store.setSplitGroupTitle("  Research Pair  ", groupID: group, matching: assignment))
        XCTAssertTrue(store.setSplitGroupEmojiIcon(emoji, groupID: group, matching: assignment))
        XCTAssertTrue(store.setSplitGroupTint(tint, groupID: group, matching: assignment))

        // What another window opens from the session as it holds it now.
        let reopened = BrowserStore(seed: store.sessionSeed)
        let metadata = try XCTUnwrap(
            reopened.spaceModel(space.id)?.splitGroups.first(where: { $0.id == group })
        )
        XCTAssertEqual(metadata.customTitle, "Research Pair")
        XCTAssertEqual(metadata.customIconSymbol.flatMap(BrowserIconSymbol.emoji(from:)), emoji)
        XCTAssertEqual(metadata.tint, tint)
        XCTAssertNotNil(metadata.titleModifiedAt)
        XCTAssertNotNil(metadata.iconModifiedAt)
        XCTAssertNotNil(metadata.tintModifiedAt)
    }

    func testDissolvingAGroupRemovesItsDurableCustomization() throws {
        let group = UUID()
        let head = makeTab("Head", group: group)
        let tail = makeTab("Tail", group: group)
        let space = makeSpace(tabs: [head, tail])
        let assignment = BrowserSpaceRuntimeAssignment(space: space)
        let store = makeStore(space: space, selectedTabID: head.id)
        XCTAssertTrue(store.setSplitGroupTitle("Temporary Pair", groupID: group, matching: assignment))

        XCTAssertTrue(store.removeTabFromSplit(tail.id, matching: assignment))

        let repaired = try XCTUnwrap(store.spaceModel(space.id))
        XCTAssertNil(repaired.splitGroups.first(where: { $0.id == group }))
        XCTAssertTrue(repaired.splitGroups.isEmpty)
    }

    func testRepairRetainsMetadataWhileOnlyOneSyncedMemberHasArrived() throws {
        let group = UUID()
        let lone = makeTab("First Arrival", group: group)
        let metadata = SplitGroupState.Seed(id: group, customTitle: "Synced Pair", titleModifiedAt: mutationDate)
        let space = SpaceState.Seed(
            name: "Work",
            symbol: "briefcase.fill",
            accent: .indigo,
            folders: [],
            tabs: [lone],
            splitGroups: [metadata]
        )

        let store = makeStore(space: space, selectedTabID: lone.id)

        XCTAssertEqual(
            try XCTUnwrap(store.spaceModel(space.id)).splitGroups.map(\.seed),
            [metadata],
            "Runtime repair cannot erase metadata before the remaining CloudKit tab records arrive."
        )
    }

    // MARK: - Option-Click Split & Drag-Out Detach

    func testOptionClickSplitsCurrentSavedAndOwnPinnedTabsAndRejectsSelfStartPageAndFullSplit() throws {
        let active = makeTab("Active")
        let regular = makeTab("Regular")
        let saved = makeTab("Saved", placement: .saved)
        let pinned = makeTab("Pinned", placement: .pinned)
        let startPage = TabState.Seed(
            title: "Start Page",
            url: nil,
            placement: .current,
            folderID: nil,
            splitGroupID: nil,
            lastActivatedAt: Date(timeIntervalSince1970: 0)
        )
        let space = makeSpace(tabs: [active, regular, saved, pinned, startPage])
        let assignment = BrowserSpaceRuntimeAssignment(space: space)
        let store = makeStore(space: space, selectedTabID: active.id)

        XCTAssertFalse(store.canOpenTabInSplitWithSelectedTab(active.id, matching: assignment))
        XCTAssertFalse(store.canOpenTabInSplitWithSelectedTab(startPage.id, matching: assignment))

        XCTAssertTrue(store.canOpenTabInSplitWithSelectedTab(regular.id, matching: assignment))
        XCTAssertTrue(store.openTabInSplitWithSelectedTab(regular.id, matching: assignment))
        XCTAssertEqual(store.shownCards.map(\.id), [active.id, regular.id])

        // Saved tab stays in saved placement while a copy joins the split (3 panes).
        XCTAssertTrue(store.canOpenTabInSplitWithSelectedTab(saved.id, matching: assignment))
        XCTAssertTrue(store.openTabInSplitWithSelectedTab(saved.id, matching: assignment))
        XCTAssertEqual(store.shownSpace?.tabs.model(saved.id)?.placement, .saved)
        XCTAssertEqual(store.shownCards.count, 3)

        // Own pinned tab stays pinned while a copy fills the 4th split pane.
        XCTAssertTrue(store.canOpenTabInSplitWithSelectedTab(pinned.id, matching: assignment))
        XCTAssertTrue(store.openTabInSplitWithSelectedTab(pinned.id, matching: assignment))
        XCTAssertEqual(store.shownSpace?.tabs.model(pinned.id)?.placement, .pinned)
        XCTAssertEqual(store.shownCards.count, CapacityLimits.current.splitMembers)

        // Full 4-pane split refuses another tab.
        let fifth = makeTab("Fifth")
        let fullSpace = makeSpace(tabs: store.shownSpace!.tabs.models.map(\.seed) + [fifth])
        let fullAssignment = BrowserSpaceRuntimeAssignment(space: fullSpace)
        let fullStore = makeStore(space: fullSpace, selectedTabID: active.id)
        XCTAssertFalse(fullStore.canOpenTabInSplitWithSelectedTab(fifth.id, matching: fullAssignment))
        XCTAssertFalse(fullStore.openTabInSplitWithSelectedTab(fifth.id, matching: fullAssignment))
    }

    func testOptionClickOpensSharedPinnedTabFromPrimarySpaceInSubSpaceSplit() throws {
        let sharedPin = makeTab("SharedPin", placement: .pinned)
        let primarySpace = makeSpace(name: "Primary", tabs: [makeTab("PrimaryHome"), sharedPin])
        let store = makeStore(space: primarySpace, selectedTabID: primarySpace.tabs.first?.id)
        try store.addSubSpace(after: primarySpace.id)

        let subSpace = try XCTUnwrap(store.shownSpace)
        XCTAssertNotEqual(subSpace.id, primarySpace.id)
        let activeURL = try XCTUnwrap(URL(string: "https://example.com/subspace-active"))
        let createdActive = try XCTUnwrap(
            store.openSessionTab(.page(activeURL, title: "SubSpaceActive"), in: subSpace.id)
        )
        let assignment = BrowserSpaceRuntimeAssignment(space: subSpace)

        XCTAssertTrue(store.canOpenTabInSplitWithSelectedTab(sharedPin.id, matching: assignment))
        XCTAssertTrue(store.openTabInSplitWithSelectedTab(sharedPin.id, matching: assignment))

        let updated = try XCTUnwrap(store.spaceModel(subSpace.id))
        XCTAssertEqual(updated.tabs.models.filter { $0.splitGroupID != nil }.count, 2)
        XCTAssertEqual(updated.shownTab(createdActive)?.url, activeURL.absoluteString)
    }

    func testOptionSplitClickMatcherRequiresExactOptionModifier() {
        XCTAssertTrue(BrowserTabSelectionMonitor.isOptionSplitClick(.option))
        XCTAssertFalse(BrowserTabSelectionMonitor.isOptionSplitClick([]))
        XCTAssertFalse(BrowserTabSelectionMonitor.isOptionSplitClick(.shift))
        XCTAssertFalse(BrowserTabSelectionMonitor.isOptionSplitClick([.option, .command]))
    }

    func testDetachingSplitTabLeavesRemainingPanesIntactForThreeAndDissolvesForTwo() throws {
        let group = UUID()
        let first = makeTab("First", group: group)
        let second = makeTab("Second", group: group)
        let third = makeTab("Third", group: group)
        let space = makeSpace(tabs: [first, second, third])
        let assignment = BrowserSpaceRuntimeAssignment(space: space)
        let store = makeStore(space: space, selectedTabID: second.id)

        XCTAssertTrue(store.removeTabFromSplit(third.id, matching: assignment))
        var model = try XCTUnwrap(store.spaceModel(space.id))
        XCTAssertNil(model.shownTab(third.id)?.splitGroupID)
        XCTAssertEqual(model.tabs.models.filter { $0.splitGroupID == group }.count, 2)

        XCTAssertTrue(store.removeTabFromSplit(second.id, matching: assignment))
        model = try XCTUnwrap(store.spaceModel(space.id))
        XCTAssertNil(model.shownTab(first.id)?.splitGroupID)
        XCTAssertNil(model.shownTab(second.id)?.splitGroupID)
        XCTAssertTrue(model.splitGroups.isEmpty)
    }

    private func makeStore(
        folders: [FolderState.Seed] = [],
        tabs: [TabState.Seed],
        selectedTabID: UUID?
    ) -> BrowserStore {
        makeStore(space: makeSpace(folders: folders, tabs: tabs), selectedTabID: selectedTabID)
    }

    /// A window showing `space` on `selectedTabID`.
    private func makeStore(space: SpaceState.Seed, selectedTabID: UUID?) -> BrowserStore {
        BrowserStore(
            seed: SessionState.Seed(spaces: [space]),
            showing: space.id, tabs: selectedTabID.map { [space.id: $0] } ?? [:]
        )
    }

    private func makeSpace(
        name: String = "Work",
        folders: [FolderState.Seed] = [],
        tabs: [TabState.Seed]
    ) -> SpaceState.Seed {
        SpaceState.Seed(
            name: name,
            symbol: "briefcase.fill",
            accent: .indigo,
            folders: folders,
            tabs: tabs
        )
    }

    private func makeTab(
        _ title: String,
        placement: TabPlacement = .current,
        folderID: UUID? = nil,
        group: UUID? = nil
    ) -> TabState.Seed {
        TabState.Seed(
            title: title,
            url: URL(string: "https://example.com/\(title.replacingOccurrences(of: " ", with: "-"))"),
            placement: placement,
            folderID: folderID,
            splitGroupID: group,
            lastActivatedAt: Date(timeIntervalSince1970: 0)
        )
    }
}
