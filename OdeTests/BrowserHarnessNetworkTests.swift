import Foundation
import XCTest

@testable import Ode

/// A test-harness launch starts no network activity of its own: no tab icon
/// lookups, no favicon fallback, no filter lists and no update checks. A test
/// that needs one names it.
@MainActor
final class BrowserHarnessNetworkTests: XCTestCase {
    private static let harness = ["ODE_TEST_HARNESS": "1"]

    private static func harness(asking activities: String) -> [String: String] {
        harness.merging(["ODE_TEST_HARNESS_NETWORK": activities]) { $1 }
    }

    func testAHarnessLaunchLeavesEveryActivityOffUntilATestNamesIt() {
        for activity in BrowserHarnessNetwork.Activity.allCases {
            XCTAssertTrue(BrowserHarnessNetwork.allows(activity, environment: [:]), "\(activity)")
            XCTAssertFalse(BrowserHarnessNetwork.allows(activity, environment: Self.harness), "\(activity)")
            XCTAssertTrue(BrowserHarnessNetwork.allows(activity, environment: Self.harness(asking: "all")))
            XCTAssertTrue(
                BrowserHarnessNetwork.allows(activity, environment: Self.harness(asking: "other, \(activity.rawValue)"))
            )
        }
        XCTAssertFalse(BrowserHarnessNetwork.allows(.tabIcons, environment: Self.harness(asking: "filterLists")))
    }

    func testAHarnessLaunchLooksUpNoTabIcons() throws {
        let stored = try BrowserStoredSessionHarness(seed: .preview)
        let launch = BrowserLaunchEnvironment(values: [:], isXCTestRuntime: false)
        XCTAssertNotNil(BrowserTabIconBackfill.forLaunch(stored.store, environment: launch, processEnvironment: [:]))
        XCTAssertNil(
            BrowserTabIconBackfill.forLaunch(stored.store, environment: launch, processEnvironment: Self.harness))
        XCTAssertNotNil(
            BrowserTabIconBackfill.forLaunch(
                stored.store, environment: launch, processEnvironment: Self.harness(asking: "tabIcons")))
    }

    func testAHarnessLaunchFetchesNoFallbackFavicon() async throws {
        let fetches = FetchLog()
        let fetch: @Sendable (URL) async -> Data? = { url in
            await fetches.record(url.absoluteString)
            return nil
        }
        let page = try XCTUnwrap(URL(string: "https://site.example/page"))
        let quiet = BrowserFaviconFallbackLoader(
            download: BrowserFaviconFallbackLoader.networkDownload(environment: Self.harness, fetch: fetch))
        let quietIcon = await quiet.data(for: page, profileID: UUID())
        XCTAssertNil(quietIcon)
        var asked = await fetches.entries
        XCTAssertTrue(asked.isEmpty)

        let asking = BrowserFaviconFallbackLoader(
            download: BrowserFaviconFallbackLoader.networkDownload(
                environment: Self.harness(asking: "faviconFallback"), fetch: fetch))
        _ = await asking.data(for: page, profileID: UUID())
        asked = await fetches.entries
        XCTAssertEqual(asked, ["https://site.example/favicon.ico"])
    }

    func testAHarnessLaunchDownloadsNoFilterLists() async throws {
        let core = OdeCore()
        let due = try core.query(DueFilterDownloads())
        XCTAssertFalse(due.isEmpty, "A new core has lists due")
        let fetches = FetchLog()
        let fetch: @Sendable (FilterDownload, URLSession) async -> any Intent = { download, _ in
            await fetches.record(download.url)
            return FilterDownloadFailed(id: download.id)
        }

        let quiet = BrowserFilterListUpdater(core: core, environment: Self.harness, fetch: fetch)
        XCTAssertFalse(quiet.downloadsLists)
        await quiet.check()
        var asked = await fetches.entries
        XCTAssertTrue(asked.isEmpty)

        let asking = BrowserFilterListUpdater(
            core: core, environment: Self.harness(asking: "filterLists"), fetch: fetch)
        await asking.check()
        asked = await fetches.entries
        XCTAssertEqual(Set(asked), Set(due.map(\.url)))
    }

    /// Update checks were already off in every isolated launch; a harness
    /// launch is one.
    func testAHarnessLaunchChecksForNoUpdates() {
        let launch = BrowserLaunchEnvironment(
            values: ["ODE_ISOLATED_SESSION": "1", "ODE_TEST_HARNESS": "1"], isXCTestRuntime: false)
        XCTAssertFalse(BrowserSoftwareUpdateService.forLaunch(launch, isRelease: true).isEnabled)
    }
}

/// What a stand-in network was asked for, in order.
private actor FetchLog {
    private(set) var entries: [String] = []

    func record(_ entry: String) {
        entries.append(entry)
    }
}
