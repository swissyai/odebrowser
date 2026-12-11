import AppKit
import Foundation
import XCTest

@testable import Ode

final class BrowserRecentScreenshotsTests: XCTestCase {
    private var tempFolder: URL!

    override func setUpWithError() throws {
        tempFolder = FileManager.default.temporaryDirectory
            .appending(path: "ode-screenshots-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempFolder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tempFolder.path)
        try? FileManager.default.removeItem(at: tempFolder)
    }

    func testScanFolderFiltersByScreenCaptureMetadataAndSortsNewestFirst() throws {
        let olderURL = tempFolder.appending(path: "Screenshot Older.png")
        let newerURL = tempFolder.appending(path: "Screenshot Newer.png")
        let nonCaptureURL = tempFolder.appending(path: "Regular Photo.png")
        let plainURL = tempFolder.appending(path: "Plain File.png")
        let hiddenURL = tempFolder.appending(path: ".Hidden Capture.png")
        let subfolderURL = tempFolder.appending(path: "Subfolder", directoryHint: .isDirectory)

        try Data([0x01, 0x02]).write(to: olderURL)
        try Data([0x03, 0x04, 0x05]).write(to: newerURL)
        try Data([0x06]).write(to: nonCaptureURL)
        try Data([0x07]).write(to: plainURL)
        try Data([0x08]).write(to: hiddenURL)
        try FileManager.default.createDirectory(at: subfolderURL, withIntermediateDirectories: true)

        let olderDate = Date(timeIntervalSince1970: 1_780_000_100)
        let newerDate = Date(timeIntervalSince1970: 1_780_000_900)
        try FileManager.default.setAttributes([.creationDate: olderDate], ofItemAtPath: olderURL.path)
        try FileManager.default.setAttributes([.creationDate: newerDate], ofItemAtPath: newerURL.path)

        try writeScreenCaptureAttribute(true, to: olderURL)
        try writeScreenCaptureAttribute(true, to: newerURL)
        try writeScreenCaptureAttribute(false, to: nonCaptureURL)
        try writeScreenCaptureAttribute(true, to: hiddenURL)

        let result = BrowserMacScreenshotDiscovery.scanFolder(tempFolder)
        guard case .loaded(let screenshots) = result else {
            return XCTFail("Expected .loaded result, got \(result)")
        }

        XCTAssertEqual(
            screenshots.map(\.url.standardizedFileURL),
            [newerURL.standardizedFileURL, olderURL.standardizedFileURL]
        )
        XCTAssertEqual(screenshots.map(\.fileSize), [3, 2])
    }

    func testNormalizeDropsTrashMissingAndNonFileEntriesDeduplicatesAndCapsCount() throws {
        let keptOne = tempFolder.appending(path: "First.png")
        let keptTwo = tempFolder.appending(path: "Second.png")
        let missing = tempFolder.appending(path: "Missing.png")
        let hidden = tempFolder.appending(path: ".Secret.png")
        let trashDir = tempFolder.appending(path: ".Trash", directoryHint: .isDirectory)
        let trashed = trashDir.appending(path: "Trashed.png")

        try FileManager.default.createDirectory(at: trashDir, withIntermediateDirectories: true)
        try Data([0x01]).write(to: keptOne)
        try Data([0x02]).write(to: keptTwo)
        try Data([0x03]).write(to: hidden)
        try Data([0x04]).write(to: trashed)

        let t1 = Date(timeIntervalSince1970: 1_780_000_100)
        let t2 = Date(timeIntervalSince1970: 1_780_000_200)
        let t3 = Date(timeIntervalSince1970: 1_780_000_300)

        let candidates = [
            BrowserMacScreenshotCandidate(url: keptOne, capturedAt: t1, fileSize: 100, isScreenCapture: true),
            BrowserMacScreenshotCandidate(url: keptOne, capturedAt: t2, fileSize: nil, isScreenCapture: true),
            BrowserMacScreenshotCandidate(url: keptTwo, capturedAt: t3, fileSize: 200, isScreenCapture: true),
            BrowserMacScreenshotCandidate(url: missing, capturedAt: t3, fileSize: 50, isScreenCapture: true),
            BrowserMacScreenshotCandidate(url: hidden, capturedAt: t3, fileSize: 50, isScreenCapture: true),
            BrowserMacScreenshotCandidate(url: trashed, capturedAt: t3, fileSize: 50, isScreenCapture: true),
            BrowserMacScreenshotCandidate(url: tempFolder, capturedAt: t3, fileSize: nil, isScreenCapture: true),
            BrowserMacScreenshotCandidate(
                url: URL(string: "https://example.com/screen.png")!,
                capturedAt: t3,
                fileSize: 50,
                isScreenCapture: true
            ),
            BrowserMacScreenshotCandidate(url: keptTwo, capturedAt: t3, fileSize: 200, isScreenCapture: false),
        ]

        let normalized = BrowserMacScreenshotDiscovery.normalize(candidates)
        XCTAssertEqual(
            normalized.map(\.url.standardizedFileURL),
            [keptTwo.standardizedFileURL, keptOne.standardizedFileURL]
        )
        XCTAssertEqual(normalized.last?.capturedAt, t2)
        XCTAssertEqual(normalized.last?.fileSize, 100)

        let capped = BrowserMacScreenshotDiscovery.normalize(candidates, maxCount: 1)
        XCTAssertEqual(capped.map(\.url.standardizedFileURL), [keptTwo.standardizedFileURL])
    }

    func testScanFolderReportsAccessDeniedWhenUnreadable() throws {
        // Root does not get EACCES from chmod 000, so skip only if running as root.
        guard getuid() != 0 else { return }

        let unreadable = tempFolder.appending(path: "Locked", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: unreadable, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: unreadable.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: unreadable.path) }

        let result = BrowserMacScreenshotDiscovery.scanFolder(unreadable)
        XCTAssertEqual(result, .accessDenied(unreadable))
    }

    @MainActor
    func testConfiguredLocationUsesScreencapturePreferenceAndFallsBackToDesktop() throws {
        let suiteName = "ode.tests.screencapture.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set("~/Pictures/My Captures", forKey: "location")
        let configured = BrowserMacScreenshotPreferences.systemConfiguredLocation(defaults: defaults)
        let expected = URL(
            fileURLWithPath: ("~/Pictures/My Captures" as NSString).expandingTildeInPath,
            isDirectory: true
        )
        XCTAssertEqual(configured?.standardizedFileURL, expected.standardizedFileURL)

        defaults.set("   ", forKey: "location")
        let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        XCTAssertEqual(
            BrowserMacScreenshotPreferences.systemConfiguredLocation(defaults: defaults)?.standardizedFileURL,
            desktop?.standardizedFileURL
        )
    }

    @MainActor
    func testControllerDiscoveryLifecycleStartsOnlyWhileActiveAndStopsOnPauseAndLock() async throws {
        let suiteName = "ode.tests.screenshot-prefs.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let firstFile = tempFolder.appending(path: "First.png")
        let secondFile = tempFolder.appending(path: "Second.png")
        try Data([0x01]).write(to: firstFile)
        try Data([0x02]).write(to: secondFile)

        let preferences = BrowserMacScreenshotPreferences(defaults: defaults, systemDefaults: defaults)
        try preferences.rememberFolder(tempFolder)

        let spotlight = FakeSpotlightSource()
        let watcher = FakeFolderWatcher()
        let firstCapture = BrowserRecentScreenshot(
            url: firstFile,
            capturedAt: Date(timeIntervalSince1970: 1_780_000_100),
            fileSize: 1
        )
        let secondCapture = BrowserRecentScreenshot(
            url: secondFile,
            capturedAt: Date(timeIntervalSince1970: 1_780_000_200),
            fileSize: 1
        )

        let scanQueue = ScreenshotScanQueue(
            payloads: [
                .loaded([firstCapture]),
                .loaded([firstCapture, secondCapture]),
            ],
            fallback: .loaded([firstCapture, secondCapture])
        )
        var previewed: [URL] = []
        var copied: [URL] = []
        var revealed: [URL] = []
        var opened: [URL] = []
        var notices: [BrowserNotice] = []

        let controller = BrowserMacRecentScreenshotsController(
            preferences: preferences,
            spotlightSource: spotlight,
            folderWatcher: watcher,
            scanFolder: { _ in scanQueue.nextResult() },
            openFile: { opened.append($0) },
            revealFile: { revealed.append($0) },
            previewFile: { previewed.append($0) },
            copyFile: {
                copied.append($0)
                return true
            },
            postNotice: { notices.append($0) }
        )

        XCTAssertFalse(controller.isDiscovering)
        XCTAssertEqual(spotlight.startCount, 0)
        XCTAssertEqual(watcher.startCount, 0)
        XCTAssertEqual(scanQueue.scanCount, 0)

        controller.setActive(true)
        try await waitUntil(timeout: .seconds(5)) { watcher.isWatching && controller.screenshots.count == 1 }
        XCTAssertTrue(controller.isDiscovering)
        XCTAssertTrue(spotlight.isRunning)
        XCTAssertEqual(spotlight.startCount, 1)
        XCTAssertEqual(scanQueue.scanCount, 1)

        // Calling setActive(true) repeatedly does not restart discovery.
        controller.setActive(true)
        XCTAssertEqual(spotlight.startCount, 1)
        XCTAssertEqual(watcher.startCount, 1)

        // Spotlight overlapping the same file deduplicates cleanly.
        spotlight.emit([firstCapture])
        XCTAssertEqual(controller.screenshots.count, 1)

        // Watcher change triggers an updated folder scan.
        watcher.emitChange()
        try await waitUntil(timeout: .seconds(5)) { controller.screenshots.count == 2 }
        XCTAssertEqual(
            controller.screenshots.map(\.url.standardizedFileURL),
            [
                secondCapture.url.standardizedFileURL,
                firstCapture.url.standardizedFileURL,
            ])

        // Pausing stops Spotlight and the folder watcher immediately, and ignores late updates.
        controller.setActive(false)
        XCTAssertFalse(controller.isDiscovering)
        XCTAssertFalse(spotlight.isRunning)
        XCTAssertFalse(watcher.isWatching)
        spotlight.emit([])
        XCTAssertEqual(controller.screenshots.count, 2)

        // Row actions forward to the configured handlers.
        controller.perform(.quickLook, on: secondCapture)
        controller.perform(.copyFile, on: secondCapture)
        controller.perform(.revealInFinder, on: secondCapture)
        controller.perform(.open, on: secondCapture)
        XCTAssertEqual(previewed, [secondFile])
        XCTAssertEqual(copied, [secondFile])
        XCTAssertEqual(revealed, [secondFile])
        XCTAssertEqual(opened, [secondFile])
        XCTAssertEqual(notices, [.copied])

        // Missing files are pruned instead of handing out dead paths.
        try FileManager.default.removeItem(at: secondFile)
        controller.perform(.open, on: secondCapture)
        XCTAssertEqual(opened.count, 1)
        XCTAssertEqual(controller.screenshots.map(\.url.standardizedFileURL), [firstCapture.url.standardizedFileURL])

        // Resuming starts discovery again, and locking clears sensitive filenames immediately.
        controller.setActive(true)
        try await waitUntil(timeout: .seconds(5)) { watcher.isWatching }
        XCTAssertEqual(spotlight.startCount, 2)
        controller.clearForLockedSpace()
        XCTAssertFalse(controller.isDiscovering)
        XCTAssertFalse(spotlight.isRunning)
        XCTAssertFalse(watcher.isWatching)
        XCTAssertTrue(controller.screenshots.isEmpty)
        XCTAssertNil(controller.folderAccessDeniedURL)
    }

    @MainActor
    func testUtilityListPreparationSearchesFiltersGroupsAndRespectsLockedSpaceForScreenshots() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let formatter = ISO8601DateFormatter()
        let now = try XCTUnwrap(formatter.date(from: "2026-08-08T12:00:00Z"))
        let threeDaysAgo = try XCTUnwrap(calendar.date(byAdding: .day, value: -3, to: now))
        let twoWeeksAgo = try XCTUnwrap(calendar.date(byAdding: .day, value: -14, to: now))

        let todayShot = BrowserRecentScreenshot(
            url: tempFolder.appending(path: "Sidebar Menu.png"),
            capturedAt: now,
            fileSize: 100
        )
        let weekShot = BrowserRecentScreenshot(
            url: tempFolder.appending(path: "Settings Capture.png"),
            capturedAt: threeDaysAgo,
            fileSize: 200
        )
        let monthShot = BrowserRecentScreenshot(
            url: tempFolder.appending(path: "Menu Archive.png"),
            capturedAt: twoWeeksAgo,
            fileSize: 300
        )
        let allShots = [weekShot, monthShot, todayShot]

        let space = try XCTUnwrap(BrowserUtilityListPreviewFixture.historySpaceModel)
        let lockedRequest = BrowserUtilityListRequest(
            surface: .screenshots,
            space: space,
            downloads: [],
            screenshots: allShots,
            searchText: "",
            filter: .all,
            isUnlocked: false
        )
        XCTAssertTrue(lockedRequest.screenshots.isEmpty)

        let searchRequest = BrowserUtilityListRequest(
            surface: .screenshots,
            space: space,
            downloads: [],
            screenshots: allShots,
            searchText: "menu",
            filter: .all,
            isUnlocked: true
        )
        let searchSections = BrowserUtilityListPreparation.sections(
            for: searchRequest,
            now: now,
            calendar: calendar
        )
        XCTAssertEqual(
            searchSections.flatMap(\.items).compactMap(screenshotFilename),
            ["Sidebar Menu.png", "Menu Archive.png"]
        )

        let todayRequest = BrowserUtilityListRequest(
            surface: .screenshots,
            space: space,
            downloads: [],
            screenshots: allShots,
            searchText: "",
            filter: .screenshotsToday,
            isUnlocked: true
        )
        XCTAssertEqual(
            BrowserUtilityListPreparation.sections(for: todayRequest, now: now, calendar: calendar)
                .flatMap(\.items)
                .compactMap(screenshotFilename),
            ["Sidebar Menu.png"]
        )

        let weekRequest = BrowserUtilityListRequest(
            surface: .screenshots,
            space: space,
            downloads: [],
            screenshots: allShots,
            searchText: "",
            filter: .screenshotsPastWeek,
            isUnlocked: true
        )
        XCTAssertEqual(
            BrowserUtilityListPreparation.sections(for: weekRequest, now: now, calendar: calendar)
                .flatMap(\.items)
                .compactMap(screenshotFilename),
            ["Sidebar Menu.png", "Settings Capture.png"]
        )
    }

    private func screenshotFilename(_ item: BrowserUtilityListItem) -> String? {
        guard case .screenshot(let screenshot) = item else { return nil }
        return screenshot.filename
    }

    private func writeScreenCaptureAttribute(_ flag: Bool, to url: URL) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: flag, format: .binary, options: 0)
        let result = data.withUnsafeBytes { buffer in
            setxattr(
                url.path,
                BrowserMacScreenshotDiscovery.screenCaptureExtendedAttribute,
                buffer.baseAddress,
                buffer.count,
                0,
                0
            )
        }
        XCTAssertEqual(result, 0)
    }
}

@MainActor
private final class FakeSpotlightSource: BrowserMacScreenshotLiveSource {
    private(set) var isRunning = false
    private(set) var startCount = 0
    private var onUpdate: (@MainActor ([BrowserRecentScreenshot]) -> Void)?

    func start(searchScopes: [Any], onUpdate: @escaping @MainActor ([BrowserRecentScreenshot]) -> Void) {
        isRunning = true
        startCount += 1
        self.onUpdate = onUpdate
    }

    func stop() {
        isRunning = false
        onUpdate = nil
    }

    func emit(_ results: [BrowserRecentScreenshot]) {
        onUpdate?(results)
    }
}

@MainActor
private final class FakeFolderWatcher: BrowserMacScreenshotFolderWatching {
    private(set) var isWatching = false
    private(set) var startCount = 0
    private var onChange: (@MainActor () -> Void)?

    func startWatching(_ folderURL: URL, onChange: @escaping @MainActor () -> Void) {
        isWatching = true
        startCount += 1
        self.onChange = onChange
    }

    func stopWatching() {
        isWatching = false
        onChange = nil
    }

    func emitChange() {
        onChange?()
    }
}

private final class ScreenshotScanQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var payloads: [BrowserMacScreenshotFolderScanResult]
    private let fallback: BrowserMacScreenshotFolderScanResult
    private var count = 0

    init(payloads: [BrowserMacScreenshotFolderScanResult], fallback: BrowserMacScreenshotFolderScanResult) {
        self.payloads = payloads
        self.fallback = fallback
    }

    var scanCount: Int {
        lock.withLock { count }
    }

    func nextResult() -> BrowserMacScreenshotFolderScanResult {
        lock.withLock {
            count += 1
            return payloads.isEmpty ? fallback : payloads.removeFirst()
        }
    }
}
