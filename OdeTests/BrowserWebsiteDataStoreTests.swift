import WebKit
import XCTest

@testable import Ode

@MainActor
final class BrowserWebsiteDataStoreTests: XCTestCase {
    /// A review that opens a copy of the installed session carries the
    /// installed profile IDs. The stores it opens and removes must never be the
    /// installed app's, and relaunching the same review finds its own again.
    func testNamedIsolatedLaunchNeverOpensOrRemovesTheInstalledProfileStores() async throws {
        let profile = UUID()
        let installed = BrowserLaunchEnvironment(values: [:], isXCTestRuntime: false)
        let review = Self.namedIsolatedLaunch("review-a")
        let reviewStore = review.websiteDataStoreIdentifier(forProfileID: profile)

        XCTAssertEqual(installed.websiteDataStoreIdentifier(forProfileID: profile), profile)
        XCTAssertNotEqual(reviewStore, profile)
        XCTAssertEqual(
            Self.namedIsolatedLaunch("review-a").websiteDataStoreIdentifier(forProfileID: profile), reviewStore)
        XCTAssertNotEqual(
            Self.namedIsolatedLaunch("review-b").websiteDataStoreIdentifier(forProfileID: profile), reviewStore)
        XCTAssertNotEqual(review.websiteDataStoreIdentifier(forProfileID: UUID()), reviewStore)

        let installedStores = [profile, BrowserLegacyExtensionWebsiteDataStore.identifier(forProfileID: profile)]
        var removed: [UUID] = []
        let remover = WebKitBrowserWebsiteDataStoreRemover(
            identifierProvider: { installedStores + [reviewStore] },
            removeDataStore: { removed.append($0) },
            clearDataStore: { _ in XCTFail("No fallback should be needed") },
            completeCleanup: { _ in },
            storeIdentifier: { review.websiteDataStoreIdentifier(forProfileID: $0) })
        try await remover.removeProfile(profile, ephemeral: false)
        XCTAssertEqual(removed, [reviewStore])
    }

    func testSiteDataMatchingIncludesTheHostAndItsParentRecords() {
        XCTAssertTrue(
            BrowserWebsiteDataStore.matchesDataRecord(
                displayName: "localhost",
                host: "api.localhost"
            )
        )
        XCTAssertTrue(
            BrowserWebsiteDataStore.matchesDataRecord(
                displayName: "api.localhost",
                host: "api.localhost"
            )
        )
        XCTAssertFalse(
            BrowserWebsiteDataStore.matchesDataRecord(
                displayName: "notlocalhost.example",
                host: "localhost"
            )
        )
    }

    func testSiteCookieRemovalIncludesParentDomainsButNotUnrelatedSites() {
        XCTAssertTrue(BrowserWebsiteDataStore.includesCookieDomainForRemoval("localhost", host: "api.localhost"))
        XCTAssertTrue(
            BrowserWebsiteDataStore.includesCookieDomainForRemoval(
                ".localhost",
                host: "api.localhost"
            )
        )
        XCTAssertTrue(
            BrowserWebsiteDataStore.includesCookieDomainForRemoval(
                "api.localhost",
                host: "api.localhost"
            )
        )
        XCTAssertFalse(
            BrowserWebsiteDataStore.includesCookieDomainForRemoval(
                ".example.com",
                host: "api.localhost"
            )
        )
    }

    func testRemovingAProfileAlsoRemovesItsLegacyHostedExtensionStore() async throws {
        let profile = UUID()
        let hostedID = BrowserLegacyExtensionWebsiteDataStore.identifier(forProfileID: profile)
        var removed: [UUID] = []
        let remover = WebKitBrowserWebsiteDataStoreRemover(
            identifierProvider: { [profile, hostedID] },
            removeDataStore: { removed.append($0) },
            clearDataStore: { _ in XCTFail("No fallback should be needed") })
        try await remover.removePersistentDataStore(forProfile: profile)
        XCTAssertEqual(removed, [profile, hostedID])
        XCTAssertNotEqual(hostedID, profile)
    }

    func testPersistentStoreCachesInstanceAcrossRepeatedCallsAndPageReleases() async throws {
        let profile = UUID()
        defer { BrowserWebsiteDataStore.evictPersistentStores(forProfile: profile) }

        let binding = WebKitEngineBinding(keepsProfilesInMemory: false)
        let creation = CreatePage(
            pageID: UUID(), profileID: profile, isPrivate: false, windowID: UUID(), restoreState: nil)

        let firstStore: WKWebsiteDataStore = autoreleasepool {
            let page = binding.build(creation, in: nil, popup: nil)
            return page.webView.configuration.websiteDataStore
        }

        let secondStore = binding.store(
            for: CreatePage(
                pageID: UUID(), profileID: profile, isPrivate: false, windowID: UUID(), restoreState: nil))
        let directStore = BrowserWebsiteDataStore.persistent(forProfile: profile)
        let existingStore = await binding.existingStore(for: profile, ephemeral: false)()

        XCTAssertTrue(firstStore === secondStore)
        XCTAssertTrue(firstStore === directStore)
        XCTAssertTrue(firstStore === existingStore)
    }

    func testConcurrentExistingStoreLookupsReturnIdenticalInstance() async throws {
        let profile = UUID()
        let identifier = BrowserLaunchEnvironment.current.websiteDataStoreIdentifier(forProfileID: profile)
        defer { BrowserWebsiteDataStore.evictPersistentStores(forProfile: profile) }

        let (enteredStream, enteredContinuation) = AsyncStream<Void>.makeStream()
        let (releaseStream, releaseContinuation) = AsyncStream<Void>.makeStream()
        let firstLookup = Task { @MainActor in
            await BrowserWebsiteDataStore.existingStoreOnDisk(
                forProfile: profile,
                allDataStoreIdentifiers: {
                    enteredContinuation.yield()
                    enteredContinuation.finish()
                    var iterator = releaseStream.makeAsyncIterator()
                    await iterator.next()
                    return [identifier]
                })
        }

        var enteredIterator = enteredStream.makeAsyncIterator()
        await enteredIterator.next()
        let secondStore = BrowserWebsiteDataStore.persistent(forProfile: profile)
        releaseContinuation.finish()

        let firstStore = await firstLookup.value
        XCTAssertTrue(firstStore === secondStore)
    }

    func testEvictingPersistentStoresDropsCachedInstance() {
        let profile = UUID()
        defer { BrowserWebsiteDataStore.evictPersistentStores(forProfile: profile) }

        let store = BrowserWebsiteDataStore.persistent(forProfile: profile)
        XCTAssertTrue(BrowserWebsiteDataStore.cachedPersistentStore(forProfile: profile) === store)

        BrowserWebsiteDataStore.evictPersistentStores(forProfile: profile)
        XCTAssertNil(BrowserWebsiteDataStore.cachedPersistentStore(forProfile: profile))
    }

    private static func namedIsolatedLaunch(_ isolationID: String) -> BrowserLaunchEnvironment {
        BrowserLaunchEnvironment(
            values: ["ODE_ISOLATED_SESSION": "1", "ODE_ISOLATED_PERSISTENCE_ID": isolationID],
            isXCTestRuntime: false)
    }
}
