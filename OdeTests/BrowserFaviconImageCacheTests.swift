import CoreGraphics
import Foundation
import XCTest

@testable import Ode

final class BrowserFaviconImageCacheTests: XCTestCase {
    func testLateWaiterFromCompletedLeaseCannotClearNewerSameGenerationLease() {
        let key = BrowserFaviconImageCacheKey(
            payload: BrowserFaviconPayloadIdentity(hashing: Data([0x01])),
            maximumPixelSize: 64
        )
        var registry = BrowserFaviconImageCacheRequestRegistry()
        let firstWaiter = registry.lease(for: key) {
            Task<CGImage?, Never> { nil }
        }
        let lateWaiter = registry.lease(for: key) {
            Task<CGImage?, Never> { nil }
        }

        XCTAssertEqual(firstWaiter.token, lateWaiter.token)
        XCTAssertTrue(registry.complete(firstWaiter, for: key))

        let newerLease = registry.lease(for: key) {
            Task<CGImage?, Never> { nil }
        }
        XCTAssertNotEqual(firstWaiter.token, newerLease.token)
        XCTAssertFalse(registry.complete(lateWaiter, for: key))
        let observedLease = registry.lease(for: key) {
            Task<CGImage?, Never> { nil }
        }
        XCTAssertEqual(observedLease.token, newerLease.token)
        XCTAssertTrue(registry.complete(observedLease, for: key))
    }

    func testPurgePreventsOlderDecodeFromRepopulatingOrClearingNewRequest() async throws {
        let inlinePNG = try XCTUnwrap(
            Data(
                base64Encoded:
                    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
            )
        )
        let oldImage = try XCTUnwrap(
            BrowserFaviconImageDecoder.decodeSynchronously(
                inlinePNG,
                maximumPixelSize: 64
            )
        )
        let newImage = try XCTUnwrap(
            BrowserFaviconImageDecoder.decodeSynchronously(
                inlinePNG,
                maximumPixelSize: 32
            )
        )
        let decoder = ControlledDecoder(results: [oldImage, newImage])
        let cache = BrowserFaviconImageCache(decode: decoder.decode)
        let payload = Data([0x11, 0x22, 0x33])

        let oldRequest = Task {
            await cache.image(for: payload, maximumPixelSize: 64)
        }
        let oldRequestStarted = await decoder.waitUntilStarted(request: 0)
        XCTAssertTrue(oldRequestStarted)

        await cache.removeAll()

        let newRequest = Task {
            await cache.image(for: payload, maximumPixelSize: 64)
        }
        let newRequestStarted = await decoder.waitUntilStarted(request: 1)
        XCTAssertTrue(newRequestStarted)

        decoder.complete(request: 1)
        let newValue = await newRequest.value
        let newResult = try XCTUnwrap(newValue)
        XCTAssertTrue(newResult === newImage)

        decoder.complete(request: 0)
        let oldValue = await oldRequest.value
        XCTAssertNil(oldValue)

        let cachedValue = await cache.image(for: payload, maximumPixelSize: 64)
        let cached = try XCTUnwrap(cachedValue)
        XCTAssertTrue(cached === newImage)
        XCTAssertEqual(decoder.requestCount, 2)
    }

    /// A decode that starts and finishes only when the test says so.
    ///
    /// Both directions are signalled rather than polled. Waiting for a start by
    /// yielding a fixed number of times made this test depend on how much CPU the
    /// machine had spare: under a concurrent build the detached decode had not begun
    /// within the budget and the test failed on a machine where nothing was wrong.
    /// A continuation resumed by the decode itself has no budget to run out of — if
    /// the decode never starts, the test hangs and XCTest reports that instead of
    /// blaming the wrong thing.
    private final class ControlledDecoder: @unchecked Sendable {
        private let lock = NSLock()
        private let results: [CGImage]
        private let completions: [DispatchSemaphore]
        private var count = 0
        private var startWaiters: [Int: CheckedContinuation<Void, Never>] = [:]

        init(results: [CGImage]) {
            self.results = results
            completions = results.map { _ in DispatchSemaphore(value: 0) }
        }

        var requestCount: Int {
            lock.withLock { count }
        }

        func decode(data _: Data, maximumPixelSize _: Int) -> CGImage? {
            let index = lock.withLock {
                defer { count += 1 }
                return count
            }
            announceStart(of: index)
            completions[index].wait()
            return results[index]
        }

        /// Suspends until the decoder has entered request `index`. Returns `true`
        /// once it has, so the caller can assert on the fact rather than assume it.
        func waitUntilStarted(request index: Int) async -> Bool {
            await withCheckedContinuation { continuation in
                let hasStarted = lock.withLock {
                    if count > index { return true }
                    startWaiters[index] = continuation
                    return false
                }
                if hasStarted { continuation.resume() }
            }
            return true
        }

        func complete(request index: Int) {
            completions[index].signal()
        }

        private func announceStart(of index: Int) {
            let waiter = lock.withLock { startWaiters.removeValue(forKey: index) }
            waiter?.resume()
        }
    }

    @MainActor
    func testMemoryPressureEvictsSharedCachesAndDiskBackedFaviconsWithLazyReload() async throws {
        let inlinePNG = try XCTUnwrap(
            Data(
                base64Encoded:
                    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
            ))

        // 1. Shared caches: image cache, palette loader, emoji choices, card images.
        BrowserCommandPaletteCardImages.shared.removeAll()
        _ = await BrowserFaviconImageCache.shared.decodedImage(for: inlinePNG, maximumPixelSize: 32)
        let hasDecoded = await BrowserFaviconImageCache.shared.hasAnalysis(for: inlinePNG, maximumPixelSize: 32)
        XCTAssertTrue(hasDecoded)

        _ = await BrowserFaviconPaletteLoader.shared.palette(for: inlinePNG)
        _ = BrowserTabEmojiChoices.choices(in: BrowserEmojiCategory.all[0])
        XCTAssertTrue(BrowserTabEmojiChoices.isCacheLoaded)
        XCTAssertTrue(BrowserCommandPaletteCardImages.shared.keep(inlinePNG, for: "https://example.test/p.png"))
        XCTAssertEqual(BrowserCommandPaletteCardImages.shared.cachedImageCount, 1)

        BrowserMemoryPressureMonitor.relieveSharedCachesSync()
        await BrowserMemoryPressureMonitor.relieveSharedActorCaches()

        let hasDecodedAfter = await BrowserFaviconImageCache.shared.hasAnalysis(for: inlinePNG, maximumPixelSize: 32)
        XCTAssertFalse(hasDecodedAfter)
        let paletteCountAfter = await BrowserFaviconPaletteLoader.shared.cachedEntryCount
        XCTAssertEqual(paletteCountAfter, 0)
        XCTAssertFalse(BrowserTabEmojiChoices.isCacheLoaded)
        XCTAssertEqual(BrowserCommandPaletteCardImages.shared.cachedImageCount, 0)

        // 2. Fallback loader & site icon finder evict cached bytes and reload on demand.
        let fallbackCounter = ActorCallCounter()
        let fallbackLoader = BrowserFaviconFallbackLoader { _ in
            fallbackCounter.increment()
            return inlinePNG
        }
        let fallbackURL = try XCTUnwrap(URL(string: "https://fallback.example/page"))
        let profileID = UUID()
        _ = await fallbackLoader.data(for: fallbackURL, profileID: profileID)
        _ = await fallbackLoader.data(for: fallbackURL, profileID: profileID)
        XCTAssertEqual(fallbackCounter.value, 1)
        await fallbackLoader.removeAllCaches()
        let fallbackCacheCount = await fallbackLoader.cachedEntryCount
        XCTAssertEqual(fallbackCacheCount, 0)
        _ = await fallbackLoader.data(for: fallbackURL, profileID: profileID)
        XCTAssertEqual(fallbackCounter.value, 2)

        // 3. FaviconAssets: disk-backed store evicts non-presented slots and reloads from disk;
        //    in-memory store preserves all slots across memory pressure.
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ode-favicon-pressure-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let firstTab = TabState.Seed.startPage()
        let secondTab = TabState.Seed.startPage()
        let space = SpaceState.Seed(
            name: "Work", symbol: "briefcase", accent: .indigo, folders: [], tabs: [firstTab, secondTab])

        let fileStore = BrowserFaviconFileStore(rootDirectory: tempDir)
        let browser = BrowserStore(seed: SessionState.Seed(spaces: [space]))
        let workspace = try XCTUnwrap(browser.workspaceModel)
        browser.core.state.favicons.keep(workspace, in: fileStore)
        fileStore.reconcile(inlinePNG, tabID: firstTab.id)
        fileStore.reconcile(inlinePNG, tabID: secondTab.id)
        await fileStore.flushPendingWrites()

        _ = browser.core.state.favicons.displayIcon(of: firstTab.id)
        _ = browser.core.state.favicons.displayIcon(of: secondTab.id)
        XCTAssertNotNil(browser.core.state.favicons.icon(of: firstTab.id))
        XCTAssertNotNil(browser.core.state.favicons.icon(of: secondTab.id))

        browser.core.state.favicons.relieveMemoryPressure(keepingPresented: [firstTab.id])
        XCTAssertNotNil(browser.core.state.favicons.icon(of: firstTab.id), "presented tab keeps its in-memory icon")
        XCTAssertNil(browser.core.state.favicons.icon(of: secondTab.id), "non-presented tab evicts raw bytes")
        let reloaded = browser.core.state.favicons.displayIcon(of: secondTab.id)
        XCTAssertEqual(reloaded?.data, inlinePNG, "evicted slot reloads lazily from disk")

        // In-memory store must NOT evict icons under memory pressure.
        let memoryStore = InMemoryBrowserFaviconStore()
        let memBrowser = BrowserStore(seed: SessionState.Seed(spaces: [space]))
        let memWorkspace = try XCTUnwrap(memBrowser.workspaceModel)
        memBrowser.core.state.favicons.keep(memWorkspace, in: memoryStore)
        memoryStore.reconcile(inlinePNG, tabID: secondTab.id)
        _ = memBrowser.core.state.favicons.displayIcon(of: secondTab.id)
        memBrowser.core.state.favicons.relieveMemoryPressure(keepingPresented: [firstTab.id])
        XCTAssertNotNil(
            memBrowser.core.state.favicons.icon(of: secondTab.id),
            "in-memory store must retain non-presented slots")
    }
}

private final class ActorCallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func increment() { lock.withLock { count += 1 } }
}
