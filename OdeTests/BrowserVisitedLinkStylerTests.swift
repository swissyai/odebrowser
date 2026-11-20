import AppKit
import WebKit
import XCTest

@testable import Ode

final class BrowserVisitedLinkStylerTests: XCTestCase {
    func testVisitedURLPayloadUsesOnlyNormalizedWebHistory() throws {
        let history = [
            HistoryEntryState(
                url: try XCTUnwrap(URL(string: "https://arc.net/#download")),
                title: "Arc",
                firstVisitedAt: .now,
                lastVisitedAt: .now
            ),
            HistoryEntryState(
                url: try XCTUnwrap(URL(string: "file:///tmp/private")),
                title: "Local",
                firstVisitedAt: .now,
                lastVisitedAt: .now
            ),
        ]

        XCTAssertEqual(
            BrowserVisitedLinkStyler.normalizedVisitedURLStrings(history),
            ["https://arc.net/"]
        )
    }

    @MainActor
    func testStylerHighlightsAMatchingLinkWithoutExposingHistoryToThePage() async throws {
        let webView = try await webView(
            html:
                """
                <style>
                  a:link { color: rgb(12, 34, 56); }
                  a:visited { color: rgb(184, 140, 255); }
                </style>
                <a id="result" href="https://example.com/visited?utm_source=crest">
                  Visited result
                </a>
                """,
            baseURL: try XCTUnwrap(URL(string: "https://news.example.org/article"))
        )
        let originalStyle = try await styleAttribute(of: "#result", in: webView)
        let visitedURL = try XCTUnwrap(
            URL(string: "https://example.com/visited?utm_source=crest")
        )

        await BrowserVisitedLinkStyler.apply(
            history: [
                HistoryEntryState(
                    url: visitedURL,
                    title: "Visited result",
                    firstVisitedAt: .now,
                    lastVisitedAt: .now
                )
            ],
            to: webView
        )

        let computedColor = try await computedColor(of: "#result", in: webView)
        let finalStyle = try await styleAttribute(of: "#result", in: webView)
        let pageWorldHistoryGlobalType = try await pageWorldHistoryGlobalType(in: webView)
        let pageWorldContainsHighlight = try await pageWorldContainsOdeHighlight(in: webView)
        let pageWorldMatchesVisited = try await pageWorldMatchesVisited(
            selector: "#result",
            in: webView
        )
        XCTAssertTrue(BrowserVisitedLinkStyler.containsVisitedURL(visitedURL, in: webView))
        XCTAssertEqual(computedColor, "rgb(12, 34, 56)")
        XCTAssertEqual(finalStyle, originalStyle)
        XCTAssertEqual(pageWorldHistoryGlobalType, "undefined")
        XCTAssertFalse(pageWorldContainsHighlight)
        XCTAssertFalse(pageWorldMatchesVisited)
    }

    @MainActor
    func testVisitedStateIsIsolatedBetweenWebViews() async throws {
        let workWebView = try await webView(
            html: "<a href=\"https://example.com/visited\">Work link</a>",
            baseURL: try XCTUnwrap(URL(string: "https://work.example.org/"))
        )
        let personalWebView = try await webView(
            html: "<a href=\"https://example.com/visited\">Personal link</a>",
            baseURL: try XCTUnwrap(URL(string: "https://personal.example.org/"))
        )
        let visitedURL = try XCTUnwrap(URL(string: "https://example.com/visited"))

        await BrowserVisitedLinkStyler.apply(
            history: [
                HistoryEntryState(
                    url: visitedURL,
                    title: "Visited result",
                    firstVisitedAt: .now,
                    lastVisitedAt: .now
                )
            ],
            to: workWebView
        )

        XCTAssertTrue(BrowserVisitedLinkStyler.containsVisitedURL(visitedURL, in: workWebView))
        XCTAssertFalse(
            BrowserVisitedLinkStyler.containsVisitedURL(visitedURL, in: personalWebView)
        )
    }

    @MainActor
    func testIncrementalAppendUpdatesWithoutResendingFullSnapshotAndHandlesNewDocumentVariants() async throws {
        let history: [HistoryEntryState] = try (0..<100).map { index in
            HistoryEntryState(
                url: try XCTUnwrap(URL(string: "https://site\(index).example.com/page/\(index)")),
                title: "Page \(index)",
                firstVisitedAt: .now,
                lastVisitedAt: .now
            )
        }
        let freshURL = try XCTUnwrap(URL(string: "https://fresh.example.com/post"))
        let freshRedirectURL = try XCTUnwrap(
            URL(string: "https://www.google.com/url?q=https://fresh.example.com/post")
        )
        let oldRedirectURL = try XCTUnwrap(
            URL(string: "https://www.google.com/url?q=https://site0.example.com/page/0")
        )

        let webView = try await webView(
            html: "<a href=\"\(freshRedirectURL.absoluteString)\">Fresh redirect</a>",
            baseURL: try XCTUnwrap(URL(string: "https://news.example.org/"))
        )

        var snapshot = BrowserVisitedLinkSnapshot(
            strings: BrowserVisitedLinkStyler.normalizedVisitedURLStrings(history)
        )
        await BrowserVisitedLinkStyler.applyFull(snapshot: snapshot, to: webView)
        XCTAssertTrue(
            BrowserVisitedLinkStyler.containsVisitedURL(
                try XCTUnwrap(URL(string: "https://site0.example.com/page/0")),
                in: webView
            )
        )
        XCTAssertFalse(BrowserVisitedLinkStyler.containsVisitedURL(freshURL, in: webView))

        BrowserVisitedLinkStyler.resetMetricsForTesting()
        let newStrings = BrowserVisitedLinkStyler.normalizedVisitedURLStringsTracking(for: [freshURL.absoluteString])
        snapshot.prepend(strings: newStrings)
        await BrowserVisitedLinkStyler.applyIncremental(
            newURLStrings: newStrings,
            snapshot: snapshot,
            isNewDocument: false,
            to: webView
        )

        XCTAssertEqual(BrowserVisitedLinkStyler.fullReplacementCountForTesting, 0)
        XCTAssertEqual(BrowserVisitedLinkStyler.incrementalAppendCountForTesting, 1)
        XCTAssertEqual(BrowserVisitedLinkStyler.normalizedAddressCountForTesting, 1)
        XCTAssertEqual(BrowserVisitedLinkStyler.jsPayloadStringCountForTesting, 1)
        XCTAssertTrue(
            BrowserVisitedLinkStyler.containsVisitedURL(
                try XCTUnwrap(URL(string: "https://site0.example.com/page/0")),
                in: webView
            ),
            "Incremental append must preserve previously seeded URLs."
        )
        XCTAssertTrue(BrowserVisitedLinkStyler.containsVisitedURL(freshURL, in: webView))
        XCTAssertTrue(BrowserVisitedLinkStyler.containsVisitedURL(freshRedirectURL, in: webView))

        // Navigating the same WebView to a new document checks variants without sending the 100-URL snapshot.
        let nav = VisitedLinkNavigationWaiter(webView: webView)
        webView.navigationDelegate = nav
        webView.loadHTMLString(
            "<a href=\"\(oldRedirectURL.absoluteString)\">Old redirect</a>",
            baseURL: try XCTUnwrap(URL(string: "https://search.example.org/"))
        )
        try await nav.waitForCompletion()

        let stringsBeforeNewDoc = BrowserVisitedLinkStyler.jsPayloadStringCountForTesting
        await BrowserVisitedLinkStyler.applyIncremental(
            newURLStrings: [],
            snapshot: snapshot,
            isNewDocument: true,
            to: webView
        )
        XCTAssertEqual(BrowserVisitedLinkStyler.jsPayloadStringCountForTesting, stringsBeforeNewDoc)
        XCTAssertTrue(BrowserVisitedLinkStyler.containsVisitedURL(oldRedirectURL, in: webView))
    }

    @MainActor
    func testPagePoolIncrementalNavigationAndResyncOnClearHistoryAndSpaceSwitch() async throws {
        let initialVisited = try XCTUnwrap(URL(string: "https://seeded.example.org/one"))
        let tab1 = TabState.Seed.startPage()
        let tab2 = TabState.Seed.startPage()
        let space1ID = UUID()
        let space2ID = UUID()
        let profileID = UUID()
        let space1 = SpaceState.Seed(
            id: space1ID,
            profileID: profileID,
            name: "Space 1",
            accent: .indigo,
            tabs: [tab1],
            history: [
                HistoryEntryState(
                    url: initialVisited,
                    title: "Seeded",
                    firstVisitedAt: .now,
                    lastVisitedAt: .now
                )
            ]
        )
        let space2 = SpaceState.Seed(
            id: space2ID,
            profileID: profileID,
            name: "Space 2",
            accent: .teal,
            tabs: [tab2]
        )
        let browser = BrowserStore.hostingPages(
            SessionState.Seed(spaces: [space1, space2]),
            showing: space1ID,
            tabs: [space1ID: tab1.id, space2ID: tab2.id]
        )
        let pool = BrowserPagePool(browser: browser, usesEphemeralWebsiteDataStores: true)
        defer { pool.reconcile(validTabIDs: []) }

        pool.select()
        let page1: BrowserPage = try XCTUnwrap(pool.activePage)
        let webView1 = page1.webView
        let nav1 = VisitedLinkNavigationWaiter(webView: webView1)
        webView1.navigationDelegate = nav1
        webView1.loadHTMLString("<p>Space 1</p>", baseURL: URL(string: "https://space1.example.org/")!)
        try await nav1.waitForCompletion()

        let space1Model: SpaceModel = try XCTUnwrap(browser.spaceModel(space1ID))
        BrowserVisitedLinkStyler.resetMetricsForTesting()
        await pool.styleVisitedLinks(in: space1Model)
        XCTAssertEqual(BrowserVisitedLinkStyler.fullReplacementCountForTesting, 1)
        XCTAssertTrue(BrowserVisitedLinkStyler.containsVisitedURL(initialVisited, in: webView1))

        // Record a navigation in Space 1: triggers incremental append without full replacement.
        let newVisit = URL(string: "https://incremental.example.org/page")!
        browser.core.engines.recordsApplied(
            Engines.PageRecords(
                navigations: [
                    NavigationRecorded(
                        pageID: page1.corePage.id,
                        workspaceID: browser.window.workspaceID,
                        spaceID: space1ID,
                        tabID: tab1.id,
                        url: newVisit.absoluteString
                    )
                ],
                icons: []
            )
        )
        try await waitUntil("incremental visited link applied") {
            BrowserVisitedLinkStyler.incrementalAppendCountForTesting == 1
                && BrowserVisitedLinkStyler.containsVisitedURL(newVisit, in: webView1)
        }
        XCTAssertEqual(BrowserVisitedLinkStyler.fullReplacementCountForTesting, 1)
        XCTAssertEqual(BrowserVisitedLinkStyler.jsPayloadStringCountForTesting, 2)

        // Clearing history increments epoch and triggers a full resync removing old visited links.
        browser.clearHistory(in: space1ID)
        try await waitUntil("history clear full resync") {
            BrowserVisitedLinkStyler.fullReplacementCountForTesting == 2
                && !BrowserVisitedLinkStyler.containsVisitedURL(initialVisited, in: webView1)
        }

        // Switching to Space 2 detects unseeded spaceID and runs a full resync.
        browser.selectSpace(space2ID)
        pool.select()
        let page2: BrowserPage = try XCTUnwrap(pool.activePage)
        let webView2 = page2.webView
        let nav2 = VisitedLinkNavigationWaiter(webView: webView2)
        webView2.navigationDelegate = nav2
        webView2.loadHTMLString("<p>Space 2</p>", baseURL: URL(string: "https://space2.example.org/")!)
        try await nav2.waitForCompletion()
        let space2Model: SpaceModel = try XCTUnwrap(browser.spaceModel(space2ID))
        XCTAssertTrue(page2.needsVisitedLinkResync(spaceID: space2ID, historyEpoch: space2Model.groupHistoryEpoch))
        await pool.styleVisitedLinks(in: space2Model)
        XCTAssertEqual(BrowserVisitedLinkStyler.fullReplacementCountForTesting, 3)
        XCTAssertFalse(page2.needsVisitedLinkResync(spaceID: space2ID, historyEpoch: space2Model.groupHistoryEpoch))
    }

    @MainActor
    private func webView(html: String, baseURL: URL) async throws -> WKWebView {
        let webView = WKWebView(frame: .init(x: 0, y: 0, width: 800, height: 600))
        let navigation = VisitedLinkNavigationWaiter(webView: webView)
        webView.navigationDelegate = navigation
        webView.loadHTMLString(html, baseURL: baseURL)
        try await navigation.waitForCompletion()
        return webView
    }

    @MainActor
    private func computedColor(of selector: String, in webView: WKWebView) async throws
        -> String?
    {
        try await webView.callAsyncJavaScript(
            "return getComputedStyle(document.querySelector(selector)).color",
            arguments: ["selector": selector],
            in: nil,
            contentWorld: .page
        ) as? String
    }

    @MainActor
    private func styleAttribute(of selector: String, in webView: WKWebView) async throws
        -> String?
    {
        try await webView.callAsyncJavaScript(
            "return document.querySelector(selector).getAttribute('style')",
            arguments: ["selector": selector],
            in: nil,
            contentWorld: .page
        ) as? String
    }

    @MainActor
    private func pageWorldHistoryGlobalType(in webView: WKWebView) async throws -> String? {
        try await webView.callAsyncJavaScript(
            "return typeof globalThis.__crestVisitedURLs",
            arguments: [:],
            in: nil,
            contentWorld: .page
        ) as? String
    }

    @MainActor
    private func pageWorldContainsOdeHighlight(in webView: WKWebView) async throws -> Bool {
        try await webView.callAsyncJavaScript(
            "return CSS.highlights?.has('crest-visited') ?? false",
            arguments: [:],
            in: nil,
            contentWorld: .page
        ) as? Bool ?? false
    }

    @MainActor
    private func pageWorldMatchesVisited(selector: String, in webView: WKWebView) async throws
        -> Bool
    {
        try await webView.callAsyncJavaScript(
            "return document.querySelector(selector).matches(':visited')",
            arguments: ["selector": selector],
            in: nil,
            contentWorld: .page
        ) as? Bool ?? false
    }

}

@MainActor
private final class VisitedLinkNavigationWaiter: NSObject, WKNavigationDelegate {
    private weak var webView: WKWebView?
    private var continuation: CheckedContinuation<Void, Error>?

    init(webView: WKWebView) {
        self.webView = webView
    }

    func waitForCompletion() async throws {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation?) {
        continuation?.resume()
        continuation = nil
    }

    func webView(
        _ webView: WKWebView,
        didFail navigation: WKNavigation?,
        withError error: any Error
    ) {
        continuation?.resume(throwing: error)
        continuation = nil
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation?,
        withError error: any Error
    ) {
        continuation?.resume(throwing: error)
        continuation = nil
    }
}
