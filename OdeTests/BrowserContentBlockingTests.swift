import Foundation
import WebKit
import XCTest

@testable import Ode

@MainActor
final class BrowserContentBlockingTests: XCTestCase {
    func testRegisteredWebKitDoesNotKeepItsCoreAlive() {
        weak var releasedCore: OdeCore?
        autoreleasepool {
            let core = OdeCore()
            core.engines.register(WebKitEngineBinding(keepsProfilesInMemory: true), isDefault: true)
            releasedCore = core
        }

        XCTAssertNil(releasedCore, "The core owns its engine and content rules, not the other way around.")
    }

    func testReleasedCoreRefusesUncachedRulesRatherThanDisablingProtection() async throws {
        let store = try isolatedRuleListStore()
        defer { store.remove() }
        weak var releasedCore: OdeCore?
        let provider = autoreleasepool {
            let core = OdeCore()
            releasedCore = core
            return BrowserContentRuleListProvider(core: core, ruleListStore: store.store)
        }
        XCTAssertNil(releasedCore)

        do {
            _ = try await provider.balancedRuleLists()
            XCTFail("Missing rule authority must fail explicitly, not return an unprotected empty list.")
        } catch {
            // The content-rule owner surfaces this failure through its normal
            // error path rather than treating absent protection as success.
        }
    }

    func testPagePoolReconcilesThePolicyAcrossResidentAndRecoveredTransientPages() async throws {
        let store = try isolatedRuleListStore()
        defer { store.remove() }
        let ruleList = try await BrowserContentRuleListCompiler.compile(
            identifier: "com.odebrowser.ode.tests.pool-reconciliation.\(UUID().uuidString)",
            source: blockingRuleSource(matching: "crest-pool-reconciliation\\.js$"),
            store: store.store
        )
        let provider = StubContentRuleListProvider(generations: [[ruleList]])
        let firstTab = TabState.Seed.startPage()
        let firstSpace = contentBlockingSpace(name: "Protected", tab: firstTab)
        let browser = BrowserStore.hostingPages(
            SessionState.Seed(spaces: [firstSpace]), showing: firstSpace.id, tabs: [firstSpace.id: firstTab.id],
            core: .hostingPages(contentRuleLists: provider))
        let pool = BrowserPagePool(browser: browser, browsingMode: .privateBrowsing)
        defer {
            for tabID in pool.retainedTabIDs {
                pool.unloadPage(for: tabID)
            }
        }

        await pool.prepareContentBlocking()
        XCTAssertNil(
            pool.contentBlockingErrorDescription,
            pool.contentBlockingErrorDescription ?? ""
        )
        pool.select()
        XCTAssertEqual(pool.activePage?.isContentBlockingActive, true)
        let transientLease = try XCTUnwrap(
            pool.makeTransientPageLease(
                url: URL(string: "about:blank")!,
                in: try XCTUnwrap(browser.spaceModel(firstSpace.id))
            )
        )
        XCTAssertEqual(transientLease.page?.isContentBlockingActive, true)

        var preferences = try XCTUnwrap(browser.spaceModel(firstSpace.id)).settings.browsingPreferences
        preferences.contentBlocking = .off
        browser.updateBrowsingPreferences(preferences, in: firstSpace.id)
        await pool.reconcileContentBlocking()

        XCTAssertEqual(pool.activePage?.isContentBlockingActive, false)
        XCTAssertEqual(transientLease.page?.isContentBlockingActive, false)

        // Automatic unloading waits for the document's actual draft report;
        // an unknown document must stay even when its protection is off.
        let transientPage = try XCTUnwrap(transientLease.page)
        for _ in 0..<100 where !transientPage.hasReportedTypedText {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(transientPage.hasReportedTypedText, "The local document must report its draft state.")
        XCTAssertFalse(transientPage.holdsTypedText)
        transientLease.setActive(false)
        pool.relieveMemoryPressure(.warning)
        XCTAssertNil(transientLease.page)
        transientLease.restore()
        XCTAssertEqual(transientLease.page?.isContentBlockingActive, false)

    }

    /// What a page blocked counts per site, a load reported by a second list
    /// once, until the next document starts the count again.
    func testBlockedLoadsCountPerSiteUntilTheNextDocument() {
        let blocked = BrowserPageBlockedLoads()
        XCTAssertEqual(blocked.total, 0)
        XCTAssertFalse(blocked.hasReports)

        blocked.record(URL(string: "https://www.tracker.example/pixel.gif")!, by: "balanced")
        // A second list blocking the same load reports it again.
        blocked.record(URL(string: "https://www.tracker.example/pixel.gif")!, by: "filter-lists.0")
        blocked.record(URL(string: "https://tracker.example/beacon")!, by: "filter-lists.0")
        blocked.record(URL(string: "https://ads.example/slot.js")!, by: "filter-lists.0")

        XCTAssertEqual(blocked.total, 3)
        XCTAssertEqual(blocked.sites.map(\.site), ["tracker.example", "ads.example"])
        XCTAssertEqual(blocked.sites.map(\.count), [2, 1])
        XCTAssertTrue(blocked.hasReports)

        // The same address loaded again is another load.
        blocked.record(URL(string: "https://ads.example/slot.js")!, by: "filter-lists.0")
        XCTAssertEqual(blocked.total, 4)

        blocked.reset()
        XCTAssertEqual(blocked.total, 0)
        XCTAssertEqual(blocked.sites.count, 0)
    }

    private final class CosmeticQueryRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var queryOnMain: [Bool] = []

        func recordQuery(onMain: Bool) {
            lock.withLock {
                queryOnMain.append(onMain)
            }
        }
    }

    nonisolated private static func isMainThreadNow() -> Bool {
        Thread.isMainThread
    }

    func testCosmeticFilterSessionQueriesOffMainActorAndPreservesApplyOrder() async throws {
        let core = OdeCore()
        let picker = BrowserElementPicker()
        let site = URL(string: "https://news.example/article")!
        let frame = BrowserContentFrame(
            isMainFrame: true, securityProtocol: "https", host: "news.example", port: 443, handle: NSObject())

        let recorder = CosmeticQueryRecorder()
        var evaluated: [(onMain: Bool, style: String)] = []

        let session = BrowserCosmeticFilterSession(
            core: core, spaceID: UUID(), picker: picker, siteURL: { site },
            evaluate: { _, arguments, _ in
                MainActor.assertIsolated()
                let answer = arguments["answer"] as? [String: Any]
                let style = answer?["style"] as? String ?? ""
                evaluated.append((Self.isMainThreadNow(), style))
                return nil
            },
            runQuery: { query in
                recorder.recordQuery(onMain: Self.isMainThreadNow())
                if query.first {
                    Thread.sleep(forTimeInterval: 0.03)
                }
                let tag = query.classes.first ?? "none"
                return CosmeticFilters(blocks: true, style: ".\(tag){}", procedural: [], collapse: [])
            })

        session.receive(["url": site.absoluteString, "first": true, "classes": ["first-cls"]], from: frame)
        session.receive(["url": site.absoluteString, "first": false, "classes": ["second-cls"]], from: frame)
        session.receive(["url": site.absoluteString, "first": false, "classes": ["third-cls"]], from: frame)

        for _ in 0..<200 where evaluated.count < 3 {
            try await Task.sleep(for: .milliseconds(10))
        }

        XCTAssertEqual(evaluated.count, 3)
        XCTAssertEqual(recorder.queryOnMain, [false, false, false], "core.query must run off @MainActor")
        XCTAssertEqual(evaluated.map(\.onMain), [true, true, true], "evaluate must run on @MainActor")
        XCTAssertEqual(evaluated.map(\.style), [".first-cls{}", ".second-cls{}", ".third-cls{}"])
    }

    func testTurningOffOdeProtectionPreservesAnotherInstalledRuleList() async throws {
        let odeIdentifier = "com.odebrowser.ode.tests.owned-rules.\(UUID().uuidString)"
        let extensionIdentifier = "com.odebrowser.ode.tests.extension-rules.\(UUID().uuidString)"
        let odeRuleList = try await BrowserContentRuleListCompiler.compile(
            identifier: odeIdentifier,
            source: blockingRuleSource(matching: "crest-script\\.js$")
        )
        let extensionRuleList = try await BrowserContentRuleListCompiler.compile(
            identifier: extensionIdentifier,
            source: blockingRuleSource(matching: "extension-script\\.js$")
        )
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("crest-exact-rule-removal-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: directory) }

        do {
            let documentURL = directory.appendingPathComponent("index.html")
            try Data(
                #"""
                <!doctype html><html><body>
                  <script src="crest-script.js"></script>
                  <script src="extension-script.js"></script>
                </body></html>
                """#.utf8
            ).write(to: documentURL)
            try Data("window.crestOwnedScriptLoaded = true;".utf8).write(
                to: directory.appendingPathComponent("crest-script.js")
            )
            try Data("window.crestExtensionScriptLoaded = true;".utf8).write(
                to: directory.appendingPathComponent("extension-script.js")
            )

            let space = try XCTUnwrap(SessionState.Seed.preview.spaces.first)
            let browser = BrowserStore.hostingPages(.preview)
            // A popup shares its opener's user content controller, so it holds
            // rule lists Ode did not install.
            let opener = try XCTUnwrap(
                browser.openWebKitPage(in: space.id, for: try XCTUnwrap(space.tabs.first).id))
            defer { opener.core.release(keepingState: false) }
            let configuration = BrowserPageConfiguration.make(
                forProfile: space.profileID,
                websiteDataStore: .nonPersistent(),
                contentRuleList: odeRuleList
            )
            configuration.userContentController.add(extensionRuleList)
            let page = try XCTUnwrap(
                browser.openWebKitPopup(
                    from: opener.webKit, configuration: configuration,
                    loading: URLRequest(url: try XCTUnwrap(URL(string: "about:blank")))
                ).map {
                    opened in
                    BrowserPage(
                        corePage: opened.core,
                        webKitPage: opened.webKit,
                        dialogPresenter: BrowserDialogPresenter(),
                        downloadCenter: BrowserDownloadCenter(),
                        permissionCenter: BrowserSitePermissionCenter(),
                        spaceID: space.id,
                        profileID: space.profileID,
                        spaceName: space.settings.name,
                        contentRuleList: odeRuleList
                    )
                })
            defer { page.release(keepingState: false) }

            page.applyContentBlocking(policy: .off, balancedRuleList: odeRuleList)
            let startingNavigationCount = page.completedNavigationCount
            page.webView.loadFileURL(documentURL, allowingReadAccessTo: directory)
            try await waitUntil(
                "the local content-blocking document", timeout: .seconds(5), interval: .milliseconds(50)
            ) { page.completedNavigationCount > startingNavigationCount }

            let odeScriptLoaded =
                try await page.webView.evaluateJavaScript(
                    "window.crestOwnedScriptLoaded === true"
                ) as? Bool
            let extensionScriptLoaded =
                try await page.webView.evaluateJavaScript(
                    "window.crestExtensionScriptLoaded === true"
                ) as? Bool
            XCTAssertEqual(odeScriptLoaded, true)
            XCTAssertEqual(extensionScriptLoaded, false)
        } catch {
            await BrowserContentRuleListCompiler.remove(identifier: odeIdentifier)
            await BrowserContentRuleListCompiler.remove(identifier: extensionIdentifier)
            throw error
        }
        await BrowserContentRuleListCompiler.remove(identifier: odeIdentifier)
        await BrowserContentRuleListCompiler.remove(identifier: extensionIdentifier)
    }

    func testFilterListUpdateSwapsRulesWithoutReloadingResidentPages() async throws {
        let documents = try TrackerDocuments()
        defer { documents.remove() }
        let store = try isolatedRuleListStore()
        defer { store.remove() }
        let firstGeneration = try await BrowserContentRuleListCompiler.compile(
            identifier: "com.odebrowser.ode.tests.first-generation.\(UUID().uuidString)",
            source: blockingRuleSource(matching: "first-tracker\\.js$"),
            store: store.store
        )
        let secondGeneration = try await BrowserContentRuleListCompiler.compile(
            identifier: "com.odebrowser.ode.tests.second-generation.\(UUID().uuidString)",
            source: blockingRuleSource(matching: "second-tracker\\.js$"),
            store: store.store
        )
        let provider = StubContentRuleListProvider(
            generations: [[firstGeneration], [secondGeneration]]
        )
        let activeTab = TabState.Seed.startPage()
        let backgroundTab = TabState.Seed.startPage()
        let space = contentBlockingSpace(
            name: "Protected",
            tabs: [activeTab, backgroundTab]
        )
        let browser = BrowserStore.hostingPages(
            SessionState.Seed(spaces: [space]), showing: space.id, tabs: [space.id: backgroundTab.id],
            core: .hostingPages(contentRuleLists: provider))
        let pool = BrowserPagePool(browser: browser, browsingMode: .privateBrowsing)
        defer {
            for tabID in pool.retainedTabIDs {
                pool.unloadPage(for: tabID)
            }
        }

        await pool.prepareContentBlocking()
        pool.select()
        let backgroundPage = try XCTUnwrap(pool.activePage)
        pool.present(tab: activeTab.id, in: space.id)
        let activePage = try XCTUnwrap(pool.activePage)
        XCTAssertFalse(activePage === backgroundPage)

        for page in [activePage, backgroundPage] {
            try await documents.load(into: page)
            let trackers = try await documents.trackerState(in: page)
            XCTAssertEqual(trackers, [false, true])
            try await documents.markSentinel(in: page)
        }
        let activeNavigationCount = activePage.completedNavigationCount
        let backgroundNavigationCount = backgroundPage.completedNavigationCount

        await pool.reloadContentBlocking()

        // The swap must reach both pages without disturbing either document.
        try await Task.sleep(for: .milliseconds(400))
        for (page, navigationCount) in [
            (activePage, activeNavigationCount),
            (backgroundPage, backgroundNavigationCount),
        ] {
            let keptSentinel = try await documents.hasSentinel(in: page)
            let trackers = try await documents.trackerState(in: page)
            XCTAssertEqual(page.completedNavigationCount, navigationCount)
            XCTAssertFalse(page.live.isLoading)
            XCTAssertTrue(keptSentinel)
            XCTAssertEqual(trackers, [false, true])
            XCTAssertEqual(page.isContentBlockingActive, true)
        }

        // The next navigation in each page is the one that answers to the new
        // rules: the first tracker is allowed again and the second is blocked.
        for page in [activePage, backgroundPage] {
            try await documents.load(into: page)
            let trackers = try await documents.trackerState(in: page)
            XCTAssertEqual(trackers, [true, false])
        }
    }

    func testThePageCountsTheLoadsItsRulesBlocked() async throws {
        let documents = try TrackerDocuments()
        defer { documents.remove() }
        let store = try isolatedRuleListStore()
        defer { store.remove() }
        let ruleList = try await BrowserContentRuleListCompiler.compile(
            identifier: "com.odebrowser.ode.tests.blocked-loads.\(UUID().uuidString)",
            source: blockingRuleSource(matching: "first-tracker\\.js$"),
            store: store.store
        )
        let tab = TabState.Seed.startPage()
        let space = contentBlockingSpace(name: "Protected", tab: tab)
        let browser = BrowserStore.hostingPages(
            SessionState.Seed(spaces: [space]), showing: space.id, tabs: [space.id: tab.id],
            core: .hostingPages(contentRuleLists: StubContentRuleListProvider(generations: [[ruleList]])))
        let pool = BrowserPagePool(browser: browser, browsingMode: .privateBrowsing)
        defer {
            for tabID in pool.retainedTabIDs {
                pool.unloadPage(for: tabID)
            }
        }
        await pool.prepareContentBlocking()
        pool.select()
        let page = try XCTUnwrap(pool.activePage)

        for _ in 0..<2 {
            try await documents.load(into: page)
            let trackers = try await documents.trackerState(in: page)
            XCTAssertEqual(trackers, [false, true])
            for _ in 0..<40 where page.blockedLoads.total == 0 {
                try await Task.sleep(for: .milliseconds(25))
            }
            // Each document counts its own loads; a reload starts again.
            XCTAssertEqual(page.blockedLoads.total, 1)
            XCTAssertEqual(page.blockedLoads.sites.count, 1)
        }
    }

    private func isolatedRuleListStore() throws -> IsolatedRuleListStore {
        try IsolatedRuleListStore()
    }

    func testContentRuleChunkStabilityAcrossSingleListUpdates() async throws {
        let store = try IsolatedRuleListStore()
        defer { store.remove() }
        let core = OdeCore()
        let browser = BrowserStore.hostingPages(
            SessionState.Seed(spaces: [contentBlockingSpace(name: "Protected", tab: TabState.Seed.startPage())]),
            core: core)
        _ = browser

        let due = try core.query(DueFilterDownloads())
        let easyListDownload = try XCTUnwrap(due.first { $0.url.contains("easylist.txt") })
        let easyPrivacyDownload = try XCTUnwrap(due.first { $0.url.contains("easyprivacy.txt") })

        var easyListLines = ["! Title: EasyList"]
        easyListLines.reserveCapacity(75_002)
        for index in 0..<75_000 {
            easyListLines.append("||el-host\(index).example^")
        }
        var easyPrivacyLines = ["! Title: EasyPrivacy"]
        easyPrivacyLines.reserveCapacity(25_002)
        for index in 0..<25_000 {
            easyPrivacyLines.append("||ep-host\(index).example^")
        }

        try core.send(
            FilterDownloadFetched(
                id: easyListDownload.id, text: easyListLines.joined(separator: "\n"), entityTag: nil, lastModified: nil
            ))
        try core.send(
            FilterDownloadFetched(
                id: easyPrivacyDownload.id, text: easyPrivacyLines.joined(separator: "\n"), entityTag: nil,
                lastModified: nil))

        // Trigger FilterLibrary's initial rule build and wait until both lists are published.
        _ = try? core.query(ContentRuleLists())
        let baselineDeadline = ContinuousClock.now + .seconds(15)
        while ContinuousClock.now < baselineDeadline {
            if let current = core.state.contentRuleLists, current.identifiers.count >= 2 {
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        let spy = CountingContentRuleListCompiler()
        let provider = BrowserContentRuleListProvider(core: core, ruleListStore: store.store, compiler: spy)
        _ = try await provider.balancedRuleLists()
        let baselineSet = try XCTUnwrap(core.state.contentRuleLists)
        XCTAssertGreaterThanOrEqual(baselineSet.identifiers.count, 3)

        spy.resetCounts()
        let clock = ContinuousClock()
        let start = clock.now
        var previousSet = baselineSet
        var reusedChunkCount = 0
        var totalChunksSeen = 0
        var earlierCustomChunks: [String] = []
        for step in 1...5 {
            let filters = (1...step).map { "||custom-\($0).example^" }.joined(separator: "\n")
            try core.send(SetCustomFilters(text: filters))
            let deadline = ContinuousClock.now + .seconds(15)
            while ContinuousClock.now < deadline {
                if let next = core.state.contentRuleLists, next != previousSet {
                    break
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            let nextSet = try XCTUnwrap(core.state.contentRuleLists)
            XCTAssertNotEqual(nextSet, previousSet)
            _ = try await provider.balancedRuleLists()
            let reused = nextSet.identifiers.filter { previousSet.identifiers.contains($0) }.count
            reusedChunkCount += reused
            totalChunksSeen += nextSet.identifiers.count
            if step <= 3 {
                let added = nextSet.identifiers.filter { !baselineSet.identifiers.contains($0) }
                earlierCustomChunks.append(contentsOf: added)
            }
            previousSet = nextSet
        }
        let elapsed = start.duration(to: clock.now)
        let available = await BrowserContentRuleListCompiler.availableIdentifiers(store: store.store)
        let storeBytes = store.diskBytes()
        let ms = Double(elapsed.components.seconds) * 1000.0 + Double(elapsed.components.attoseconds) / 1e15
        print(
            "CONTENT_RULE_BENCH: totalChunksSeen=\(totalChunksSeen) reusedChunks=\(reusedChunkCount) "
                + "lookups=\(spy.lookupCount) lookupHits=\(spy.lookupHitCount) compiles=\(spy.compileCount) "
                + "sourceQueries=\(spy.sourceQueryCount) availableInStore=\(available.count) "
                + "storeBytes=\(storeBytes) elapsedMs=\(String(format: "%.2f", ms))"
        )

        // Only the 1 changed CustomFilters chunk compiles per update (5 total across 5 updates);
        // unchanged chunks are reused in memory without re-compiling or re-querying source.
        XCTAssertEqual(totalChunksSeen, 20)
        XCTAssertEqual(reusedChunkCount, 15)
        XCTAssertEqual(spy.compileCount, 5)
        XCTAssertEqual(spy.sourceQueryCount, 5)
        // Obsolete custom chunks from generations 1..3 have been pruned from WKContentRuleListStore.
        XCTAssertLessThanOrEqual(available.count, 5)
        for obsolete in earlierCustomChunks where !previousSet.identifiers.contains(obsolete) {
            XCTAssertFalse(available.contains(obsolete))
        }

        // Across a fresh provider (simulating relaunch against the same WKContentRuleListStore),
        // one list update hits WKContentRuleListStore for all 3 unchanged chunks and compiles only 1.
        let relaunchSpy = CountingContentRuleListCompiler()
        let relaunchedProvider = BrowserContentRuleListProvider(
            core: core, ruleListStore: store.store, compiler: relaunchSpy)
        try core.send(SetCustomFilters(text: (1...6).map { "||custom-\($0).example^" }.joined(separator: "\n")))
        let relaunchDeadline = ContinuousClock.now + .seconds(15)
        while ContinuousClock.now < relaunchDeadline {
            if let next = core.state.contentRuleLists, next != previousSet {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        _ = try await relaunchedProvider.balancedRuleLists()
        XCTAssertEqual(relaunchSpy.lookupCount, 4)
        XCTAssertEqual(relaunchSpy.lookupHitCount, 3)
        XCTAssertEqual(relaunchSpy.compileCount, 1)
    }

    private func blockingRuleSource(matching urlFilter: String) -> String {
        let rules: [[String: Any]] = [
            [
                "trigger": [
                    "url-filter": urlFilter,
                    "resource-type": ["script"],
                ],
                "action": ["type": "block"],
            ]
        ]
        let data = try! JSONSerialization.data(withJSONObject: rules)
        return String(decoding: data, as: UTF8.self)
    }

    private func contentBlockingSpace(
        name: String,
        tab: TabState.Seed
    ) -> SpaceState.Seed {
        contentBlockingSpace(name: name, tabs: [tab])
    }

    private func contentBlockingSpace(
        name: String,
        tabs: [TabState.Seed]
    ) -> SpaceState.Seed {
        SpaceState.Seed(
            name: name,
            symbol: "shield",
            accent: .indigo,
            folders: [],
            tabs: tabs
        )
    }
}

private enum ContentBlockingTestError: Error {
    case unavailableRuleListStore
    case navigationTimedOut
}

/// A rule-list store of its own, so a test never sweeps or reads compiled lists
/// belonging to the app or to another test.
@MainActor
private struct IsolatedRuleListStore {
    let store: WKContentRuleListStore
    private let directory: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "crest-rule-list-store-\(UUID().uuidString)",
                isDirectory: true
            )
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        guard let store = WKContentRuleListStore(url: directory) else {
            throw ContentBlockingTestError.unavailableRuleListStore
        }
        self.store = store
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }

    func diskBytes() -> Int64 {
        guard
            let enumerator = FileManager.default.enumerator(
                at: directory, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]
            )
        else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                values.isRegularFile == true,
                let size = values.fileSize
            {
                total += Int64(size)
            }
        }
        return total
    }
}

@MainActor
private final class CountingContentRuleListCompiler: BrowserContentRuleListCompiling {
    private(set) var lookupCount = 0
    private(set) var lookupHitCount = 0
    private(set) var compileCount = 0
    private(set) var sourceQueryCount = 0

    func resetCounts() {
        lookupCount = 0
        lookupHitCount = 0
        compileCount = 0
        sourceQueryCount = 0
    }

    func compile(
        identifiers: [String],
        source: (String) throws -> String,
        store: WKContentRuleListStore
    ) async throws -> [WKContentRuleList] {
        var lists: [WKContentRuleList] = []
        for identifier in identifiers {
            lookupCount += 1
            if let existing = try? await BrowserContentRuleListCompiler.lookUp(identifier: identifier, store: store) {
                lookupHitCount += 1
                lists.append(existing)
            } else {
                sourceQueryCount += 1
                let ruleSource = try source(identifier)
                compileCount += 1
                lists.append(
                    try await BrowserContentRuleListCompiler.compile(
                        identifier: identifier,
                        source: ruleSource,
                        store: store
                    )
                )
            }
        }
        return lists
    }
}

/// A local document with two tracker scripts and a sentinel a reload would wipe,
/// which is how these tests tell a rule-list swap from a reload.
@MainActor
private struct TrackerDocuments {
    private let directory: URL
    private let documentURL: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "crest-content-blocking-swap-\(UUID().uuidString)",
                isDirectory: true
            )
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        documentURL = directory.appendingPathComponent("index.html")
        try Data(
            #"""
            <!doctype html><html><body>
              <p id="status">ready</p>
              <script src="first-tracker.js"></script>
              <script src="second-tracker.js"></script>
            </body></html>
            """#.utf8
        ).write(to: documentURL)
        try Data("window.crestFirstTrackerLoaded = true;".utf8).write(
            to: directory.appendingPathComponent("first-tracker.js")
        )
        try Data("window.crestSecondTrackerLoaded = true;".utf8).write(
            to: directory.appendingPathComponent("second-tracker.js")
        )
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }

    func load(into page: BrowserPage) async throws {
        let startingCount = page.completedNavigationCount
        page.webView.loadFileURL(documentURL, allowingReadAccessTo: directory)
        for _ in 0..<200 {
            if page.completedNavigationCount > startingCount { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw ContentBlockingTestError.navigationTimedOut
    }

    /// Whether each tracker script ran in the document that is loaded now.
    func trackerState(in page: BrowserPage) async throws -> [Bool] {
        [
            try await boolean("window.crestFirstTrackerLoaded === true", in: page),
            try await boolean("window.crestSecondTrackerLoaded === true", in: page),
        ]
    }

    func markSentinel(in page: BrowserPage) async throws {
        _ = try await page.webView.evaluateJavaScript(
            "window.crestSentinel = 'kept'; true"
        )
    }

    func hasSentinel(in page: BrowserPage) async throws -> Bool {
        try await boolean("window.crestSentinel === 'kept'", in: page)
    }

    private func boolean(_ script: String, in page: BrowserPage) async throws -> Bool {
        try await page.webView.evaluateJavaScript(script) as? Bool ?? false
    }
}

/// Hands out one rule-list generation per request, standing in for the provider
/// recompiling after a filter-list update.
@MainActor
private final class StubContentRuleListProvider: BrowserContentRuleListProviding {
    private let generations: [[WKContentRuleList]]
    private var requestCount = 0

    init(generations: [[WKContentRuleList]]) {
        precondition(!generations.isEmpty)
        self.generations = generations
    }

    func balancedRuleLists() async throws -> [WKContentRuleList] {
        defer { requestCount += 1 }
        return generations[min(requestCount, generations.count - 1)]
    }
}

extension BrowserStore {
    /// The page WebKit builds from `configuration` for a popup `opener`, a
    /// tab's page this window opened, offers the core, as a popup WebKit made
    /// would be, for a test that hosts the page itself. Nil when the core
    /// refuses it.
    fileprivate func openWebKitPopup(
        from opener: WebKitEnginePage, configuration: WKWebViewConfiguration, loading request: URLRequest
    ) -> (core: CorePage, webKit: WebKitEnginePage)? {
        guard let popup = opener.offer(WebKitPopup(configuration: configuration), for: request, foreground: false),
            let opened = core.engines.host(popup.id)
        else { return nil }
        return (opened.page, popup)
    }
}
