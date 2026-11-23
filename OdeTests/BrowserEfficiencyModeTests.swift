import AppKit
import XCTest

@testable import Ode

@MainActor
final class BrowserEfficiencyModeTests: XCTestCase {
    func testAutomaticModeFollowsLowPowerModeNotifications() throws {
        let suiteName = "BrowserEfficiencyModeTests.automatic.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let center = NotificationCenter()
        var lowPower = false
        let monitor = BrowserEfficiencyModeMonitor(
            defaults: defaults,
            notificationCenter: center,
            isLowPowerModeEnabled: { lowPower })

        XCTAssertEqual(monitor.mode, .automatic)
        XCTAssertFalse(monitor.isActive)

        lowPower = true
        center.post(name: .NSProcessInfoPowerStateDidChange, object: nil)
        XCTAssertTrue(monitor.isActive)

        lowPower = false
        center.post(name: .NSProcessInfoPowerStateDidChange, object: nil)
        XCTAssertFalse(monitor.isActive)
    }

    func testOnAndOffModesOverrideSystemLowPowerState() throws {
        let suiteName = "BrowserEfficiencyModeTests.override.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let center = NotificationCenter()
        var lowPower = false
        let monitor = BrowserEfficiencyModeMonitor(
            defaults: defaults,
            notificationCenter: center,
            isLowPowerModeEnabled: { lowPower })

        monitor.setMode(.on)
        XCTAssertTrue(monitor.isActive)

        lowPower = true
        center.post(name: .NSProcessInfoPowerStateDidChange, object: nil)
        XCTAssertTrue(monitor.isActive)

        monitor.setMode(.off)
        XCTAssertFalse(monitor.isActive)

        lowPower = false
        center.post(name: .NSProcessInfoPowerStateDidChange, object: nil)
        XCTAssertFalse(monitor.isActive)

        monitor.setMode(.automatic)
        XCTAssertFalse(monitor.isActive)
    }

    func testEfficiencyModePausesBackgroundTabPreviewsAndPreservesHoverRefresh() async throws {
        let suiteName = "BrowserEfficiencyModeTests.previews.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let center = NotificationCenter()
        var lowPower = false
        let monitor = BrowserEfficiencyModeMonitor(
            defaults: defaults,
            notificationCenter: center,
            isLowPowerModeEnabled: { lowPower })

        let runtimeStore = BrowserPageRuntimeStore(efficiencyMode: monitor)
        let pool = BrowserPagePool(browser: .hostingPages(.preview), runtimeStore: runtimeStore)
        let previews = runtimeStore.tabPreviews
        defer {
            previews.stop()
            pool.releaseWindowPresentation()
        }

        let gmail = try XCTUnwrap(URL(string: "https://mail.google.com/mail/u/0/#inbox"))
        let tabID = UUID()
        let feedURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/TabPreviews/gmail-feed.xml")
        let feed = try String(contentsOf: feedURL, encoding: .utf8)
        let answerData = try JSONSerialization.data(withJSONObject: ["status": 200, "feed": feed])
        let answer = String(decoding: answerData, as: UTF8.self)
        var reads = 0
        let document = BrowserTabPreviewDocument { _, _ in
            reads += 1
            return answer
        }
        var now = Date(timeIntervalSince1970: 1_793_556_000)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.orderFront(nil)
        defer { window.close() }
        pool.bindNativeWindow(window)

        previews.sources = {
            [BrowserTabPreviewCenter.Source(tabID: tabID, url: gmail, document: document, generation: 1)]
        }
        previews.preferences = { .default }
        previews.now = { now }
        runtimeStore.startTabPreviews()

        try await waitUntil("initial preview read completes", interval: .milliseconds(10)) {
            previews.previews[tabID] != nil
        }
        XCTAssertTrue(previews.isRunning)
        XCTAssertEqual(reads, 1)

        lowPower = true
        center.post(name: .NSProcessInfoPowerStateDidChange, object: nil)
        XCTAssertFalse(previews.isRunning, "Efficiency Mode must pause background preview polling")
        XCTAssertNotNil(previews.previews[tabID], "Cached preview stays intact while paused")

        now += BrowserTabPreviewTiming.hoverFreshness + 5
        previews.hover(tabID)
        try await waitUntil(
            "explicit hover refreshes stale preview even during Efficiency Mode", interval: .milliseconds(10)
        ) {
            reads == 2
        }

        lowPower = false
        center.post(name: .NSProcessInfoPowerStateDidChange, object: nil)
        XCTAssertTrue(previews.isRunning, "Deactivating Efficiency Mode resumes background preview polling")
    }
}
