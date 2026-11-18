import Foundation
import XCTest

@testable import Ode

/// The filter list updater asks for nothing while ad blocking is Off, Update
/// Now included, and for every list the level turns on as soon as blocking is
/// switched on. A stand-in network records what is asked; nothing is fetched.
@MainActor
final class BrowserFilterListUpdaterTests: XCTestCase {
    func testListsAreRequestedOnlyWhileAdBlockingIsOn() async throws {
        let requests = RequestLog()
        let fetch: @Sendable (FilterDownload, URLSession) async -> any Intent = { download, _ in
            await requests.record(download.url)
            return FilterDownloadFailed(id: download.id)
        }
        let core = OdeCore()
        _ = try core.send(SetContentBlockingLevel(level: .off))
        let updater = BrowserFilterListUpdater(
            core: core, environment: ["ODE_TEST_HARNESS": "1", "ODE_TEST_HARNESS_NETWORK": "filterLists"],
            fetch: fetch)
        XCTAssertTrue(updater.downloadsLists)

        await updater.check()
        _ = try core.send(RefreshFilterLists())
        await updater.check()
        var asked = await requests.entries
        XCTAssertEqual(asked, [], "Off asks for no list, Update Now included")

        _ = try core.send(SetContentBlockingLevel(level: .balanced))
        await updater.check()
        asked = await requests.entries
        XCTAssertFalse(asked.isEmpty, "Switching blocking on asks for its lists at once")
        XCTAssertTrue(asked.allSatisfy { $0.hasPrefix("https://") })
    }
}

/// What the stand-in network was asked for, in order.
private actor RequestLog {
    private(set) var entries: [String] = []

    func record(_ entry: String) {
        entries.append(entry)
    }
}
