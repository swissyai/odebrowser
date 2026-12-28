import Foundation
import SwiftUI
import XCTest

@testable import Ode

/// The namespace this file's fixed identifiers share.
private let idNamespace = "CRESTPALETTEMOD"

@MainActor
final class BrowserCommandPaletteModelActivationTests: XCTestCase {
    func testActivationCarriesExactAssignmentsAndRejectsAStaleSource() throws {
        let sourceTab = TabState.Seed.startPage(
            id: UUID.fixed(0x11, namespace: idNamespace),
            lastActivatedAt: fixedDate
        )
        let targetTab = TabState.Seed(
            id: UUID.fixed(0x12, namespace: idNamespace),
            title: "Target",
            url: URL(fileURLWithPath: "/palette-target"),
            placement: .current,
            lastActivatedAt: fixedDate
        )
        let space = SpaceState.Seed(
            id: UUID.fixed(0x21, namespace: idNamespace),
            profileID: UUID.fixed(0x31, namespace: idNamespace),
            name: "Palette",
            symbol: "command",
            accent: .indigo,
            folders: [],
            tabs: [sourceTab, targetTab]
        )
        var sourceIsAvailable = false
        var capturedSource: BrowserTabRuntimeAssignment?
        var capturedTarget: BrowserTabRuntimeAssignment?
        var dismissalCount = 0
        let browser = BrowserStore(
            seed: SessionState.Seed(spaces: [space]), showing: space.id, tabs: [space.id: sourceTab.id])
        let model = BrowserCommandPaletteModel(
            browser: browser,
            space: browser.spaceModel(space.id),
            selectedTabID: sourceTab.id,
            initialQuery: "",
            commands: nil,
            isSourceAvailable: { _ in sourceIsAvailable },
            selectTab: { source, target in
                capturedSource = source
                capturedTarget = target
                return true
            },
            openURL: { _, _, _ in false },
            dismiss: { dismissalCount += 1 }
        )
        let targetResult = try XCTUnwrap(model.items.first { $0.row.tabID == targetTab.id }?.row)

        model.activate(targetResult)
        XCTAssertNil(capturedSource)
        XCTAssertNil(capturedTarget)
        XCTAssertEqual(dismissalCount, 0)

        sourceIsAvailable = true
        model.activate(targetResult)

        XCTAssertEqual(
            capturedSource,
            BrowserTabRuntimeAssignment(
                tabID: sourceTab.id,
                spaceID: space.id,
                profileID: space.profileID
            )
        )
        XCTAssertEqual(
            capturedTarget,
            BrowserTabRuntimeAssignment(
                tabID: targetTab.id,
                spaceID: space.id,
                profileID: space.profileID
            )
        )
        XCTAssertEqual(dismissalCount, 1)
    }

    func testSuggestionsStayOffUntilTheSpaceOptsIn() async {
        let fixture = makePaletteFixture(searchSuggestionsEnabled: false)
        let recorder = SuggestionRecorder(results: ["remote result"])
        let model = makeModel(fixture: fixture, recorder: recorder)

        model.query = "crest browser"
        await model.waitForPendingResults()

        let queries = await recorder.queries
        XCTAssertTrue(queries.isEmpty)
        XCTAssertFalse(model.groups.contains { $0.section == .searchSuggestions })
    }

    func testPrivateBrowsingNeverSendsAnOptedInQuery() async {
        let fixture = makePaletteFixture(searchSuggestionsEnabled: true)
        let recorder = SuggestionRecorder(results: ["remote result"])
        let model = makeModel(
            fixture: fixture,
            isPrivateBrowsing: true,
            recorder: recorder
        )

        model.query = "private words"
        await model.waitForPendingResults()

        let queries = await recorder.queries
        XCTAssertTrue(queries.isEmpty)
        XCTAssertFalse(model.groups.contains { $0.section == .searchSuggestions })
    }

    func testOptedInSuggestionsCancelAndIgnoreStaleResponsesWithoutReorderingSelection() async {
        let fixture = makePaletteFixture(searchSuggestionsEnabled: true)
        let recorder = SuggestionRecorder(
            resultsByQuery: [
                "first words": ["stale suggestion"],
                "latest words": ["latest suggestion"],
            ],
            delayByQuery: ["first words": .milliseconds(80)]
        )
        let model = makeModel(fixture: fixture, recorder: recorder)

        model.query = "first words"
        await Task.yield()
        model.query = "latest words"
        await model.waitForPendingResults()

        XCTAssertEqual(
            model.groups.first { $0.section == .searchSuggestions }?.items.map(\.row.title),
            ["latest suggestion"]
        )
        XCTAssertFalse(model.items.contains { $0.row.title == "stale suggestion" })
        XCTAssertEqual(model.selectedResultIndex, 0)
    }

    func testSuggestionNetworkConfigurationCarriesNoCookiesOrSharedCache() {
        let configuration = BrowserSearchSuggestionClient.sessionConfiguration

        XCTAssertNil(configuration.httpCookieStorage)
        XCTAssertNil(configuration.urlCache)
        XCTAssertFalse(configuration.httpShouldSetCookies)
        XCTAssertEqual(configuration.requestCachePolicy, .reloadIgnoringLocalCacheData)
        XCTAssertLessThanOrEqual(configuration.timeoutIntervalForRequest, 5)
    }

    func testPersonalRequestsStayOffTheSuggestionClientWhileTyping() async {
        let fixture = makePaletteFixture(searchSuggestionsEnabled: true)
        let recorder = SuggestionRecorder(results: ["remote result"])
        let model = makeModel(fixture: fixture, recorder: recorder)
        for prompt in [
            "That paper about human learning with AI", "The documentation I was reading before lunch",
            "Bring back everything I was working on for Turner",
            "Show me the three alternatives I was comparing last week",
            "Open this site with my work identity", "Put away everything unrelated to my current project",
        ] {
            model.query = ""
            for length in 1...prompt.count {
                model.query = String(prompt.prefix(length))
                await model.waitForPendingResults()
            }
        }
        let sent = await recorder.queries
        XCTAssertEqual(sent, [])
        model.query = "ordinary query"
        await model.waitForPendingResults()
        let control = await recorder.queries
        XCTAssertEqual(control, ["ordinary query"])
    }

    func testLocalIntentRefindReturnsToExistingTabWithoutSendingSuggestions() async throws {
        let now = Date()
        let sourceTab = TabState.Seed(
            id: UUID.fixed(0x71, namespace: idNamespace),
            title: "Inbox",
            url: URL(string: "https://mail.example/inbox"),
            placement: .current,
            lastActivatedAt: now
        )
        let paperTab = TabState.Seed(
            id: UUID.fixed(0x72, namespace: idNamespace),
            title: "How Humans Learn with AI Systems",
            url: URL(string: "https://arxiv.org/pdf/2604.01822"),
            placement: .current,
            lastActivatedAt: now.addingTimeInterval(-3600)
        )
        var preferences = BrowsingPreferences.seeded
        preferences.followsDefaultSuggestions = false
        preferences.searchSuggestionsEnabled = true
        let space = SpaceState.Seed(
            id: UUID.fixed(0x73, namespace: idNamespace),
            profileID: UUID.fixed(0x74, namespace: idNamespace),
            name: "Research",
            tabs: [sourceTab, paperTab],
            history: [
                HistoryEntryState(
                    url: try XCTUnwrap(URL(string: "https://arxiv.org/pdf/2604.01822")),
                    title: "How Humans Learn with AI Systems",
                    firstVisitedAt: now.addingTimeInterval(-3600),
                    lastVisitedAt: now.addingTimeInterval(-3600))
            ],
            browsingPreferences: preferences
        )
        let recorder = SuggestionRecorder(results: ["remote suggestion"])
        var switchedTarget: BrowserTabRuntimeAssignment?
        let browser = BrowserStore(
            seed: SessionState.Seed(spaces: [space]), showing: space.id, tabs: [space.id: sourceTab.id])
        let model = BrowserCommandPaletteModel(
            browser: browser,
            space: browser.spaceModel(space.id),
            selectedTabID: sourceTab.id,
            initialQuery: "",
            commands: nil,
            lookups: BrowserCommandPaletteLookups(
                suggestionDebounce: .zero,
                fetchSuggestions: { address in await recorder.suggestions(from: address) }),
            isSourceAvailable: { _ in true },
            selectTab: { _, target in
                switchedTarget = target
                return true
            },
            openURL: { _, _, _ in false },
            dismiss: {}
        )

        model.query = "That paper about human learning with AI"
        await model.waitForPendingResults()

        let sentQueries = await recorder.queries
        XCTAssertTrue(sentQueries.isEmpty)
        let lead = try XCTUnwrap(model.items.first?.row)
        XCTAssertEqual(lead.kind, .tab)
        XCTAssertEqual(lead.tabID, paperTab.id)
        XCTAssertTrue(lead.keepsDetail)
        XCTAssertTrue(BrowserCommandPaletteRowLabel.detail(for: lead).contains("arxiv.org"))

        model.activate(lead)
        XCTAssertEqual(switchedTarget?.tabID, paperTab.id)
    }

    func testLocalIntentOpenInSpaceActivatesExplicitSpaceAndRespectsLocks() async throws {
        let now = Date()
        let personalID = UUID.fixed(0x81, namespace: idNamespace)
        let workID = UUID.fixed(0x82, namespace: idNamespace)
        let vaultID = UUID.fixed(0x83, namespace: idNamespace)
        let shownTab = TabState.Seed(
            id: UUID.fixed(0x84, namespace: idNamespace),
            title: "Stripe API",
            url: URL(string: "https://docs.stripe.com/api"),
            placement: .current,
            lastActivatedAt: now
        )
        let personal = SpaceState.Seed(
            id: personalID,
            profileID: UUID.fixed(0x85, namespace: idNamespace),
            name: "Personal",
            tabs: [shownTab]
        )
        let work = SpaceState.Seed(
            id: workID,
            profileID: UUID.fixed(0x86, namespace: idNamespace),
            name: "Work",
            tabs: [.startPage(id: UUID.fixed(0x87, namespace: idNamespace), lastActivatedAt: now)]
        )
        let vault = SpaceState.Seed(
            id: vaultID,
            profileID: UUID.fixed(0x88, namespace: idNamespace),
            name: "Vault",
            tabs: [
                TabState.Seed(
                    id: UUID.fixed(0x89, namespace: idNamespace),
                    title: "Locked Payroll",
                    url: URL(string: "https://payroll.example"),
                    placement: .current,
                    lastActivatedAt: now)
            ],
            accessPolicy: .deviceOwnerAuthentication
        )
        let recorder = SuggestionRecorder(results: ["remote"])
        let browser = BrowserStore(
            seed: SessionState.Seed(spaces: [personal, work, vault]), showing: personalID,
            tabs: [personalID: shownTab.id])
        let model = BrowserCommandPaletteModel(
            browser: browser,
            space: browser.spaceModel(personalID),
            selectedTabID: shownTab.id,
            initialQuery: "",
            commands: nil,
            lookups: BrowserCommandPaletteLookups(
                suggestionDebounce: .zero,
                fetchSuggestions: { address in await recorder.suggestions(from: address) }),
            isSourceAvailable: { _ in true },
            selectTab: { _, _ in false },
            openURL: { _, _, _ in false },
            dismiss: {}
        )

        // Locked Space must not offer OpenInSpace or leak its tab.
        model.query = "Open this site with my vault identity"
        await model.waitForPendingResults()
        let lockedQueries = await recorder.queries
        XCTAssertTrue(lockedQueries.isEmpty)
        XCTAssertFalse(model.items.contains { $0.row.kind == .openInSpace })
        XCTAssertFalse(model.items.contains { $0.row.title.contains("Payroll") })

        // Unlocked Space offers explicit OpenInSpace, never mutates on type, and opens on activation.
        model.query = "Open this site with my work identity"
        await model.waitForPendingResults()
        XCTAssertEqual(model.items.first?.row.card?.kind, .localNote)
        model.activateSelectedResult()
        XCTAssertEqual(browser.selectedSpaceID, personalID)
        let lead = try XCTUnwrap(model.items.first { $0.row.kind == .openInSpace }?.row)
        XCTAssertEqual(lead.kind, .openInSpace)
        XCTAssertEqual(lead.subjectID, workID)
        XCTAssertEqual(lead.address, "https://docs.stripe.com/")
        XCTAssertEqual(browser.selectedSpaceID, personalID)

        browser.selectPresentedSpace(workID)
        let workCount = browser.spaceModel(workID)?.tabs.models.count
        model.activate(lead)
        await model.waitForPendingResults()
        XCTAssertEqual(browser.spaceModel(workID)?.tabs.models.count, workCount)
        browser.selectPresentedSpace(personalID)
        model.preferencesChanged()
        await model.waitForPendingResults()
        let refreshed = try XCTUnwrap(model.items.first { $0.row.kind == .openInSpace }?.row)
        try captureLocalResults(model, name: "identity")
        model.activate(refreshed)
        XCTAssertEqual(browser.selectedSpaceID, workID)
        XCTAssertEqual(
            browser.spaceModel(workID)?.shownTab(browser.selectedTabID(in: workID)!)?.address?.absoluteString,
            "https://docs.stripe.com/")
        // Original Personal tab stays intact.
        XCTAssertEqual(
            browser.spaceModel(personalID)?.shownTab(shownTab.id)?.address?.absoluteString,
            "https://docs.stripe.com/api")
    }

    func testLocalIntentRestoreAndArchiveSetsArePreviewedAtomicAndReversible() async throws {
        let now = Date()
        let spaceID = UUID.fixed(0x91, namespace: idNamespace)
        let shownTurnerID = UUID.fixed(0x92, namespace: idNamespace)
        let relatedTurnerID = UUID.fixed(0x93, namespace: idNamespace)
        let pinnedID = UUID.fixed(0x94, namespace: idNamespace)
        let unrelatedID = UUID.fixed(0x95, namespace: idNamespace)
        let archivedTurnerID = UUID.fixed(0x96, namespace: idNamespace)

        let space = SpaceState.Seed(
            id: spaceID,
            profileID: UUID.fixed(0x97, namespace: idNamespace),
            name: "Work",
            tabs: [
                TabState.Seed(
                    id: pinnedID, title: "Calendar", url: URL(string: "https://calendar.example"),
                    placement: .pinned, lastActivatedAt: now.addingTimeInterval(-7200)),
                TabState.Seed(
                    id: shownTurnerID, title: "Turner API Docs", url: URL(string: "https://docs.turner.example/api"),
                    placement: .current, lastActivatedAt: now),
                TabState.Seed(
                    id: relatedTurnerID, title: "Turner Roadmap", url: URL(string: "https://turner.example/roadmap"),
                    placement: .current, lastActivatedAt: now.addingTimeInterval(-600)),
                TabState.Seed(
                    id: unrelatedID, title: "Flight Deals", url: URL(string: "https://flights.example/deals"),
                    placement: .current, lastActivatedAt: now.addingTimeInterval(-1800)),
            ],
            archivedTabs: [
                ArchivedTabState.Seed(
                    tab: TabState.Seed(
                        id: archivedTurnerID, title: "Turner Budget",
                        url: URL(string: "https://docs.turner.example/budget"),
                        placement: .current, lastActivatedAt: now.addingTimeInterval(-3600)),
                    archivedAt: now.addingTimeInterval(-3600),
                    reason: .closed)
            ],
            history: [
                HistoryEntryState(
                    url: try XCTUnwrap(URL(string: "https://notes.example/turner-kickoff")),
                    title: "Turner Kickoff",
                    firstVisitedAt: now.addingTimeInterval(-5400),
                    lastVisitedAt: now.addingTimeInterval(-5400))
            ]
        )

        var archiveOrder: [UUID] = []
        var archivedCallbackIDs: [UUID] = []
        var restoredUndoIDs: [UUID] = []
        let registry = BrowserCommandPaletteCommandRegistry(
            commands: [],
            didRestoreTabSet: { _, undoIDs, _ in restoredUndoIDs = undoIDs },
            didArchiveTabSet: { _, tabIDs, order in
                archivedCallbackIDs = tabIDs
                archiveOrder = order
            }
        )
        let browser = BrowserStore(
            seed: SessionState.Seed(spaces: [space]), showing: spaceID, tabs: [spaceID: shownTurnerID])

        var preferences = AppPreferences.default
        preferences.palette = preferences.palette.offering(.archivedTabs, true)
        try browser.core.send(SetAppPreferences(workspaceID: browser.family.workspaceID, preferences: preferences))

        // 1. Put away unrelated tabs: previewed, never mutates on type, archives only unrelated open tab, reversible!
        let archiveModel = BrowserCommandPaletteModel(
            browser: browser,
            space: browser.spaceModel(spaceID),
            selectedTabID: shownTurnerID,
            initialQuery: "",
            commands: registry,
            isSourceAvailable: { _ in true },
            selectTab: { _, _ in false },
            openURL: { _, _, _ in false },
            dismiss: {}
        )
        archiveModel.query = "Put away everything unrelated to my current project"
        await archiveModel.waitForPendingResults()

        XCTAssertEqual(archiveModel.items.first?.row.card?.kind, .localNote)
        archiveModel.activateSelectedResult()
        let archiveLead = try XCTUnwrap(archiveModel.items.first { $0.row.kind == .archiveSet }?.row)
        XCTAssertEqual(archiveLead.kind, .archiveSet)
        XCTAssertEqual(archiveLead.batchAction?.tabIDs, [unrelatedID])
        XCTAssertTrue(archiveModel.groups.contains { $0.section == .preview })
        XCTAssertEqual(browser.spaceModel(spaceID)?.tabs.models.count, 4)

        try captureLocalResults(archiveModel, name: "organize")
        archiveModel.activate(archiveLead)
        XCTAssertEqual(archivedCallbackIDs, [unrelatedID])
        XCTAssertEqual(browser.spaceModel(spaceID)?.tabs.models.count, 3)
        XCTAssertNil(browser.spaceModel(spaceID)?.shownTab(unrelatedID))
        XCTAssertNotNil(browser.spaceModel(spaceID)?.shownTab(pinnedID))
        XCTAssertNotNil(browser.spaceModel(spaceID)?.shownTab(shownTurnerID))
        XCTAssertNotNil(browser.spaceModel(spaceID)?.shownTab(relatedTurnerID))

        // Undo restores the archived tab.
        XCTAssertTrue(
            browser.restoreTabSet(
                archivedTabIDs: archivedCallbackIDs, addresses: [], openTabIDs: [], previousOrder: archiveOrder,
                in: spaceID))
        XCTAssertEqual(browser.spaceModel(spaceID)?.tabs.models.map(\.id), archiveOrder)
        XCTAssertNotNil(browser.spaceModel(spaceID)?.shownTab(unrelatedID))

        // 2. Bring back everything for Turner: restores archived + opens history atomically, reversible!
        let restoreModel = BrowserCommandPaletteModel(
            browser: browser,
            space: browser.spaceModel(spaceID),
            selectedTabID: shownTurnerID,
            initialQuery: "",
            commands: registry,
            isSourceAvailable: { _ in true },
            selectTab: { _, _ in false },
            openURL: { _, _, _ in false },
            dismiss: {}
        )
        restoreModel.query = "Bring back everything I was working on for Turner"
        await restoreModel.waitForPendingResults()

        XCTAssertEqual(restoreModel.items.first?.row.card?.kind, .localNote)
        restoreModel.activateSelectedResult()
        let restoreLead = try XCTUnwrap(restoreModel.items.first { $0.row.kind == .restoreSet }?.row)
        XCTAssertEqual(restoreLead.kind, .restoreSet)
        XCTAssertEqual(restoreLead.batchAction?.tabIDs, [archivedTurnerID])
        XCTAssertEqual(restoreLead.batchAction?.addresses, ["https://notes.example/turner-kickoff"])

        try captureLocalResults(restoreModel, name: "restore")
        restoreModel.activate(restoreLead)
        XCTAssertEqual(restoredUndoIDs.count, 2)
        XCTAssertNotNil(browser.spaceModel(spaceID)?.shownTab(archivedTurnerID))
        XCTAssertEqual(browser.spaceModel(spaceID)?.tabs.models.count, 6)

        // Undo re-archives the restored/opened tabs.
        XCTAssertTrue(browser.archiveTabs(restoredUndoIDs, in: spaceID))
        XCTAssertEqual(browser.spaceModel(spaceID)?.tabs.models.count, 4)
    }

    func testLocalIntentTimeWindowAndComparisonActivateThroughSwiftModel() async throws {
        let now = Date()
        let spaceID = UUID.fixed(0xA1, namespace: idNamespace)
        let shownID = UUID.fixed(0xA2, namespace: idNamespace)
        let morningDocID = UUID.fixed(0xA3, namespace: idNamespace)
        var calendar = Calendar.current
        calendar.timeZone = TimeZone.current
        calendar.firstWeekday = 2
        let thisWeek = try XCTUnwrap(calendar.dateInterval(of: .weekOfYear, for: now))
        let lastWeek = try XCTUnwrap(calendar.date(byAdding: .day, value: -3, to: thisWeek.start))
        let todayStart = calendar.startOfDay(for: now)
        // Pick a timestamp guaranteed inside "before lunch" / "earlier today" if now is after midnight:
        let earlierToday = min(todayStart.addingTimeInterval(9 * 3600), now.addingTimeInterval(-120))

        let space = SpaceState.Seed(
            id: spaceID,
            profileID: UUID.fixed(0xA4, namespace: idNamespace),
            name: "Product",
            tabs: [
                TabState.Seed(
                    id: shownID, title: "Notes", url: URL(string: "https://notes.example/today"),
                    placement: .current, lastActivatedAt: now),
                TabState.Seed(
                    id: morningDocID, title: "Swift Concurrency Docs",
                    url: URL(string: "https://docs.swift.org/swift-book/concurrency/"),
                    placement: .current, lastActivatedAt: earlierToday),
            ],
            history: [
                HistoryEntryState(
                    url: try XCTUnwrap(URL(string: "https://linear.app/pricing")),
                    title: "Linear Issue Tracker Pricing", firstVisitedAt: lastWeek, lastVisitedAt: lastWeek),
                HistoryEntryState(
                    url: try XCTUnwrap(URL(string: "https://www.atlassian.com/software/jira/pricing")),
                    title: "Jira Issue Tracker Pricing",
                    firstVisitedAt: lastWeek.addingTimeInterval(240), lastVisitedAt: lastWeek.addingTimeInterval(240)),
                HistoryEntryState(
                    url: try XCTUnwrap(URL(string: "https://shortcut.com/pricing")),
                    title: "Shortcut Issue Tracker Pricing",
                    firstVisitedAt: lastWeek.addingTimeInterval(480), lastVisitedAt: lastWeek.addingTimeInterval(480)),
            ]
        )

        let browser = BrowserStore(
            seed: SessionState.Seed(spaces: [space]), showing: spaceID, tabs: [spaceID: shownID])
        let model = BrowserCommandPaletteModel(
            browser: browser,
            space: browser.spaceModel(spaceID),
            selectedTabID: shownID,
            initialQuery: "",
            commands: nil,
            isSourceAvailable: { _ in true },
            selectTab: { _, _ in false },
            openURL: { _, _, _ in false },
            dismiss: {}
        )

        // Request 2 (earlier today / before lunch depending on local wall clock)
        model.query = "The documentation I was reading earlier today"
        await model.waitForPendingResults()
        let docLead = try XCTUnwrap(model.items.first?.row)
        XCTAssertEqual(docLead.kind, .tab)
        XCTAssertEqual(docLead.tabID, morningDocID)

        // Request 4 (three alternatives compared last week) — activates and opens all 3!
        model.query = "Show me the three alternatives I was comparing last week"
        await model.waitForPendingResults()
        XCTAssertEqual(model.items.first?.row.card?.kind, .localNote)
        model.activateSelectedResult()
        let compareLead = try XCTUnwrap(model.items.first { $0.row.kind == .restoreSet }?.row)
        XCTAssertEqual(compareLead.kind, .restoreSet)
        XCTAssertEqual(compareLead.batchAction?.addresses.count, 3)

        model.activate(compareLead)
        XCTAssertEqual(browser.spaceModel(spaceID)?.tabs.models.count, 5)
    }

    private func captureLocalResults(_ model: BrowserCommandPaletteModel, name: String) throws {
        guard let directory = ProcessInfo.processInfo.environment["ODE_PALETTE_CAPTURE"] else { return }
        for width: CGFloat in [375, 680] {
            let view = VStack(alignment: .leading, spacing: 10) {
                ForEach(model.groups) { group in
                    BrowserCommandPaletteResultGroupView(model: model, group: group)
                }
            }
            .padding(12)
            .frame(width: width)
            .background(.white)
            .environment(\.colorScheme, .light)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.cgImage)
            let bitmap = NSBitmapImageRep(cgImage: image)
            let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try data.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name)-\(Int(width)).png"))
        }
    }

    private func makePaletteFixture(
        searchSuggestionsEnabled: Bool
    ) -> (space: SpaceState.Seed, sourceTab: TabState.Seed) {
        let sourceTab = TabState.Seed.startPage(
            id: UUID.fixed(0x41, namespace: idNamespace),
            lastActivatedAt: fixedDate
        )
        let localTab = TabState.Seed(
            id: UUID.fixed(0x42, namespace: idNamespace),
            title: "Local Ode tab",
            url: URL(string: "https://example.com/crest"),
            placement: .current,
            lastActivatedAt: fixedDate
        )
        var preferences = BrowsingPreferences.seeded
        preferences.followsDefaultSuggestions = false
        preferences.searchSuggestionsEnabled = searchSuggestionsEnabled
        let space = SpaceState.Seed(
            id: UUID.fixed(0x51, namespace: idNamespace),
            profileID: UUID.fixed(0x61, namespace: idNamespace),
            name: "Suggestions",
            symbol: "magnifyingglass",
            accent: .indigo,
            folders: [],
            tabs: [sourceTab, localTab],
            browsingPreferences: preferences
        )
        return (space, sourceTab)
    }

    private func makeModel(
        fixture: (space: SpaceState.Seed, sourceTab: TabState.Seed),
        isPrivateBrowsing: Bool = false,
        recorder: SuggestionRecorder
    ) -> BrowserCommandPaletteModel {
        let browser = BrowserStore(
            seed: SessionState.Seed(spaces: [fixture.space]), showing: fixture.space.id,
            tabs: [fixture.space.id: fixture.sourceTab.id],
            browsingMode: isPrivateBrowsing ? .privateBrowsing : .standard)
        return BrowserCommandPaletteModel(
            browser: browser,
            space: browser.spaceModel(fixture.space.id),
            selectedTabID: fixture.sourceTab.id,
            initialQuery: "",
            commands: nil,
            lookups: BrowserCommandPaletteLookups(
                suggestionDebounce: .zero,
                fetchSuggestions: { address in
                    await recorder.suggestions(from: address)
                }),
            isSourceAvailable: { _ in true },
            selectTab: { _, _ in false },
            openURL: { _, _, _ in false },
            dismiss: {}
        )
    }

    private var fixedDate: Date {
        Date(timeIntervalSinceReferenceDate: 600)
    }
}

private actor SuggestionRecorder {
    private(set) var queries: [String] = []
    private let resultsByQuery: [String: [String]]
    private let delayByQuery: [String: Duration]

    init(
        results: [String] = [],
        resultsByQuery: [String: [String]] = [:],
        delayByQuery: [String: Duration] = [:]
    ) {
        self.resultsByQuery = resultsByQuery.merging(["*": results]) { current, _ in current }
        self.delayByQuery = delayByQuery
    }

    /// The suggestions for the query the engine's address carries.
    func suggestions(from address: URL) async -> [String] {
        let query =
            URLComponents(url: address, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value
            ?? ""
        queries.append(query)
        if let delay = delayByQuery[query] {
            try? await Task.sleep(for: delay)
        }
        return resultsByQuery[query] ?? resultsByQuery["*"] ?? []
    }
}
