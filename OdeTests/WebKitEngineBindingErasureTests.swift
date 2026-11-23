import XCTest

@testable import Ode

@MainActor
final class WebKitEngineBindingErasureTests: XCTestCase {
    /// WebKit erases a profile's stores when the core asks, though no page of
    /// the profile opened this run, and the deletion ends only as it answers.
    func testAnIdleWebKitEngineErasesAProfileItNeverOpenedAndReportsWhetherItCould() async {
        let stores = ErasingProfileStores()
        let core = OdeCore.hostingPages(profileStores: stores)
        let profileID = UUID()

        let deleted = await core.deleteData(
            DeleteProfileData(requestID: UUID(), profileID: profileID, ephemeral: false))
        XCTAssertTrue(deleted)
        XCTAssertEqual(stores.erased.map(\.id), [profileID])
        XCTAssertEqual(stores.erased.map(\.ephemeral), [false])

        stores.fails = true
        let failed = await core.deleteData(DeleteProfileData(requestID: UUID(), profileID: profileID, ephemeral: false))
        XCTAssertFalse(failed)
    }

    func testEraseProfileDataEvictsCachedPersistentStoreBeforeRemovingProfile() async throws {
        let profileID = UUID()
        defer { BrowserWebsiteDataStore.evictPersistentStores(forProfile: profileID) }

        let stores = ErasingProfileStores {
            XCTAssertNil(BrowserWebsiteDataStore.cachedPersistentStore(forProfile: profileID))
        }
        let binding = WebKitEngineBinding(profileStores: stores, keepsProfilesInMemory: false)
        let core = OdeCore()
        core.engines.register(binding, isDefault: true)

        let store = binding.store(
            for: CreatePage(
                pageID: UUID(), profileID: profileID, isPrivate: false, windowID: UUID(), restoreState: nil))
        XCTAssertTrue(binding.liveStores[profileID] === store)
        XCTAssertTrue(BrowserWebsiteDataStore.cachedPersistentStore(forProfile: profileID) === store)

        let deleted = await core.deleteData(
            DeleteProfileData(requestID: UUID(), profileID: profileID, ephemeral: false))
        XCTAssertTrue(deleted)
        XCTAssertNil(binding.liveStores[profileID])
        XCTAssertNil(BrowserWebsiteDataStore.cachedPersistentStore(forProfile: profileID))
        XCTAssertEqual(stores.erased.map(\.id), [profileID])
    }
}

/// A profile's stores that record what WebKit's binding erases, or refuse.
@MainActor
private final class ErasingProfileStores: BrowserEngineProfileRemoving {
    private(set) var erased: [(id: UUID, ephemeral: Bool)] = []
    private let onRemove: (@MainActor () -> Void)?
    var fails = false

    init(onRemove: (@MainActor () -> Void)? = nil) {
        self.onRemove = onRemove
    }

    func removeProfile(_ profileID: UUID, ephemeral: Bool) async throws {
        onRemove?()
        if fails { throw CancellationError() }
        erased.append((profileID, ephemeral))
    }
}
