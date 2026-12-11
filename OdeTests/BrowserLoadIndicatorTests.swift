import Foundation
import WebKit
import XCTest

@testable import Ode

/// The page's load line follows the engine alone: a quick load shows nothing,
/// a running load never stands still, and every way a load ends takes the
/// line away within `closeDuration`.
final class BrowserLoadIndicatorTests: XCTestCase {
    private let close = BrowserLoadIndicator.closeDuration

    /// A load shown from `0`, at `progress`, that ended as `ending` at `end`.
    private func ended(
        _ ending: BrowserLoadIndicator.Ending, at end: TimeInterval = 1, progress: Double = 0.4,
        reduceMotion: Bool = false
    ) -> BrowserLoadIndicator {
        var indicator = BrowserLoadIndicator()
        indicator.started(at: 0)
        indicator.progressed(progress)
        indicator.ended(ending, at: end, reduceMotion: reduceMotion)
        return indicator
    }

    func testALoadShorterThanTheDelayShowsNothing() {
        var indicator = BrowserLoadIndicator()
        indicator.started(at: 0)
        indicator.progressed(0.7)
        XCTAssertFalse(indicator.frame(at: 0.2).isVisible)
        indicator.ended(.finished, at: 0.24)
        XCTAssertFalse(indicator.isActive)
        for time in [0.24, 0.3, 0.5, 2.0] {
            XCTAssertFalse(indicator.frame(at: time).isVisible, "\(time)")
        }
    }

    func testALoadShowsOnceItRunsPastTheDelay() {
        var indicator = BrowserLoadIndicator()
        indicator.started(at: 0)
        XCTAssertFalse(indicator.frame(at: 0.249).isVisible)
        XCTAssertTrue(indicator.frame(at: 0.3).isVisible)
    }

    func testAFinishedLoadRunsToTheEndThenLeavesWithinTheCloseDuration() {
        let indicator = ended(.finished)
        let standing = indicator.frame(at: 1).fraction
        XCTAssertGreaterThanOrEqual(standing, 0.4)
        XCTAssertGreaterThan(indicator.frame(at: 1.06).fraction, standing)
        XCTAssertEqual(indicator.frame(at: 1 + BrowserLoadIndicator.finishRun).fraction, 1, accuracy: 0.0001)
        XCTAssertEqual(indicator.frame(at: 1 + BrowserLoadIndicator.finishRun).opacity, 1, accuracy: 0.0001)
        XCTAssertLessThan(indicator.frame(at: 1.18).opacity, 1)
        XCTAssertFalse(indicator.frame(at: 1 + close).isVisible)
    }

    func testAFailedLoadFadesWhereItStandsWithoutRunningToTheEnd() {
        let indicator = ended(.failed)
        let standing = indicator.frame(at: 1).fraction
        XCTAssertLessThan(standing, 1)
        for time in [1.05, 1.1, 1.15] {
            XCTAssertEqual(indicator.frame(at: time).fraction, standing, accuracy: 0.0001)
        }
        XCTAssertLessThan(indicator.frame(at: 1.1).opacity, indicator.frame(at: 1.05).opacity)
        XCTAssertFalse(indicator.frame(at: 1 + close).isVisible)
    }

    /// Stopping, a download taking over and a navigation the app cancelled
    /// all end as cancelled: the line fades where it stands.
    func testAStoppedOrCancelledLoadFadesWhereItStands() {
        let indicator = ended(.cancelled, progress: 0.2)
        let standing = indicator.frame(at: 1).fraction
        XCTAssertLessThan(standing, 1)
        XCTAssertEqual(indicator.frame(at: 1.15).fraction, standing, accuracy: 0.0001)
        XCTAssertFalse(indicator.frame(at: 1 + close).isVisible)
    }

    /// However and whenever a load ends, nothing is drawn from the close
    /// duration after it on.
    func testNothingRemainsAfterTheEngineStops() {
        for ending in [BrowserLoadIndicator.Ending.finished, .failed, .cancelled] {
            for end in [0.1, 0.25, 0.3, 1, 7, 45] {
                for reduceMotion in [false, true] {
                    let indicator = ended(ending, at: end, progress: 0.5, reduceMotion: reduceMotion)
                    for after in [close, close + 0.01, 1, 60] {
                        XCTAssertFalse(
                            indicator.frame(at: end + after, reduceMotion: reduceMotion).isVisible,
                            "\(ending) at \(end), \(after) after, reduce motion \(reduceMotion)")
                    }
                }
            }
        }
    }

    func testTheLineNeverStandsStillWhileTheEngineLoads() {
        var indicator = BrowserLoadIndicator()
        indicator.started(at: 0)
        indicator.progressed(0.1)
        let times = [0.4, 0.8, 1.5, 3, 6, 12, 30]
        let fractions = times.map { indicator.frame(at: $0).fraction }
        for (earlier, later) in zip(fractions, fractions.dropFirst()) {
            XCTAssertGreaterThan(later, earlier)
        }
        XCTAssertLessThan(fractions.last ?? 1, BrowserLoadIndicator.creepCeiling)
        XCTAssertNotEqual(indicator.frame(at: 1).highlight, indicator.frame(at: 1.3).highlight)
    }

    func testTheEnginesProgressLeadsWhenItIsAheadOfTheCreep() {
        var indicator = BrowserLoadIndicator()
        indicator.started(at: 0)
        indicator.progressed(0.95)
        XCTAssertEqual(indicator.frame(at: 0.5).fraction, 0.95, accuracy: 0.0001)
        indicator.progressed(0.5)
        XCTAssertEqual(indicator.frame(at: 0.6).fraction, 0.95, accuracy: 0.0001, "Progress never goes back")
    }

    func testReduceMotionStepsWithRealProgressWithoutAHighlightOrCreep() {
        var indicator = BrowserLoadIndicator()
        indicator.started(at: 0)
        indicator.progressed(0.6)
        let early = indicator.frame(at: 0.5, reduceMotion: true)
        XCTAssertNil(early.highlight)
        XCTAssertEqual(early.fraction, 0.5, accuracy: 0.0001)
        XCTAssertEqual(indicator.frame(at: 20, reduceMotion: true).fraction, 0.5, accuracy: 0.0001)
        indicator.ended(.finished, at: 21, reduceMotion: true)
        XCTAssertEqual(indicator.frame(at: 21.05, reduceMotion: true).fraction, 1, accuracy: 0.0001)
        XCTAssertLessThan(indicator.frame(at: 21.1, reduceMotion: true).opacity, 1)
        XCTAssertFalse(indicator.frame(at: 21 + close, reduceMotion: true).isVisible)
    }

    func testALoadThatStartsWhileTheLastOneLeavesShowsAtOnce() {
        var indicator = ended(.cancelled)
        indicator.started(at: 1.05)
        XCTAssertEqual(indicator.frame(at: 1.06).opacity, 1, accuracy: 0.0001)
        indicator.ended(.finished, at: 2)
        XCTAssertFalse(indicator.frame(at: 2 + close).isVisible)
    }

    /// How WebKit's own endings map: a connection that failed is a failure
    /// the page shows; a stop, a download taking the response and a
    /// navigation Ode cancelled to hand to another app are none.
    func testEachEngineEndingMapsToHowTheLineCloses() {
        func ending(_ domain: String, _ code: Int) -> BrowserLoadIndicator.Ending {
            BrowserLoadIndicator.Ending(
                failure: PageFailure(
                    error: NSError(domain: domain, code: code), replacedDocument: false,
                    fallbackURL: URL(string: "http://127.0.0.1:8769/")))
        }
        XCTAssertEqual(ending(NSURLErrorDomain, NSURLErrorCannotConnectToHost), .failed)
        XCTAssertEqual(ending(NSURLErrorDomain, NSURLErrorNotConnectedToInternet), .failed)
        XCTAssertEqual(ending(NSURLErrorDomain, NSURLErrorCancelled), .cancelled, "A stop")
        XCTAssertEqual(ending("WebKitErrorDomain", 102), .cancelled, "A download or a hand-off")
    }

    func testEveryWayALoadEndsReturnsToIdleOnceTheCloseHasRun() {
        for ending in [BrowserLoadIndicator.Ending.finished, .failed, .cancelled] {
            for reduceMotion in [false, true] {
                var indicator = ended(ending, at: 1, progress: 0.5, reduceMotion: reduceMotion)
                XCTAssertTrue(indicator.isActive, "\(ending) closing")
                XCTAssertEqual(try XCTUnwrap(indicator.closeEnds), 1 + close, accuracy: 1e-9)
                indicator.settle(at: 1 + close / 2)
                XCTAssertTrue(indicator.isActive, "\(ending) still closing halfway")
                indicator.settle(at: 1 + close)
                XCTAssertFalse(indicator.isActive, "\(ending), reduce motion \(reduceMotion)")
                XCTAssertNil(indicator.closeEnds)
                XCTAssertEqual(indicator.frame(at: 1 + close), .hidden)
            }
        }
    }

    func testALoadThatStartsWhileTheLastOneLeavesIsNotSettledAway() {
        var indicator = ended(.finished, at: 1)
        indicator.started(at: 1 + close / 2)
        indicator.settle(at: 1 + close * 4)
        XCTAssertTrue(indicator.isActive)
    }
}

/// The page itself: once a load has ended and its line has closed, the
/// indicator is idle, so the page draws no more frames for the line.
@MainActor
final class BrowserPageLoadLineTests: XCTestCase {
    private var pool: BrowserPagePool?

    func testThePageSettlesItsLineOnceTheCloseHasRunForEveryWayALoadEnds() async throws {
        for ending in [BrowserLoadIndicator.Ending.finished, .failed, nil] {
            let page = try makePage()
            try await waitUntil("initial Start Page load to settle", timeout: .seconds(3), interval: .milliseconds(20))
            {
                !page.isEngineLoading && !page.loadIndicator.isActive
            }
            page.isEngineLoading = true
            try await Task.sleep(for: .milliseconds(Int((BrowserLoadIndicator.appearDelay + 0.15) * 1000)))
            XCTAssertTrue(page.loadIndicator.isActive)
            // The engine says how the load ended before it stops, or, for a
            // stopped load, never.
            page.loadEnding = ending
            page.isEngineLoading = false
            try await waitUntil(
                "\(String(describing: ending)) load line to settle", timeout: .seconds(3), interval: .milliseconds(20)
            ) {
                !page.loadIndicator.isActive
            }
            XCTAssertFalse(page.loadIndicator.isActive, "\(String(describing: ending)) still drawing")
            pool = nil
        }
    }

    func testStartingANewLoadWhileClosingCancelsTheEarlierSettleAndSettlesAfterTheSecondLoad() async throws {
        let page = try makePage()
        try await waitUntil("initial Start Page load to settle", timeout: .seconds(3), interval: .milliseconds(20)) {
            !page.isEngineLoading && !page.loadIndicator.isActive
        }

        page.isEngineLoading = true
        try await Task.sleep(for: .milliseconds(Int((BrowserLoadIndicator.appearDelay + 0.15) * 1000)))
        XCTAssertTrue(page.loadIndicator.isActive)

        page.loadEnding = .finished
        page.isEngineLoading = false
        try await Task.sleep(for: .milliseconds(Int((BrowserLoadIndicator.closeDuration / 3) * 1000)))

        page.loadEnding = nil
        page.isEngineLoading = true
        try await Task.sleep(for: .milliseconds(Int((BrowserLoadIndicator.closeDuration + 0.15) * 1000)))
        XCTAssertTrue(page.loadIndicator.isActive, "A new load must cancel the earlier settle timer")

        page.loadEnding = .finished
        page.isEngineLoading = false
        try await waitUntil("second load line to settle", timeout: .seconds(3), interval: .milliseconds(20)) {
            !page.loadIndicator.isActive
        }
        XCTAssertFalse(page.loadIndicator.isActive)
        pool = nil
    }

    private func makePage() throws -> BrowserPage {
        let tab = TabState.Seed.startPage()
        let space = SpaceState.Seed(name: "Line", symbol: "circle", accent: .indigo, folders: [], tabs: [tab])
        let pool = BrowserPagePool(browser: .hostingPages(SessionState.Seed(spaces: [space])))
        self.pool = pool
        pool.present(tab: tab.id, in: space.id)
        return try XCTUnwrap(pool.activePage)
    }
}
