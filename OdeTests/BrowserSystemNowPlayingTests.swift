import Foundation
@preconcurrency import MediaPlayer
import SwiftUI
import XCTest

@testable import Ode

@MainActor
final class BrowserSystemNowPlayingTests: XCTestCase {

    func testCoordinatorPublishesStoreTruthRoutesCommandsAndClearsOnInvalidation() async throws {
        let store = BrowserMediaSessionStore()
        let endpoint = SystemNowPlayingFakeEndpoint()
        let driver = SystemNowPlayingFakeDriver()
        let coordinator = BrowserSystemNowPlayingCoordinator(
            store: store,
            driver: driver
        )
        let owner = BrowserTabRuntimeAssignment(
            tabID: UUID(),
            spaceID: UUID(),
            profileID: UUID()
        )
        let artwork = Data(repeating: 7, count: 32)
        coordinator.start()

        store.receive(
            BrowserMediaSessionPageEvent(
                documentIdentifier: "document",
                sequence: 1,
                location: "https://fixture.invalid/media",
                isInvalidated: false,
                hasActiveSession: true,
                title: "Track",
                artist: "Artist",
                album: "Album",
                artworkData: artwork,
                playbackState: .playing,
                isAudible: true,
                isMuted: false,
                availableActions: [.pause, .nextTrack]
            ),
            owner: owner,
            fallbackTitle: nil,
            endpoint: endpoint
        )
        try await waitUntil("the shared session to reach the system adapter", interval: .milliseconds(10)) {
            driver.published.compactMap { $0 }.last?.title == "Track"
        }
        XCTAssertEqual(
            driver.published.compactMap { $0 }.last?.artworkData,
            artwork
        )
        XCTAssertTrue(driver.send(.pause))
        XCTAssertFalse(driver.send(.play))
        XCTAssertEqual(endpoint.actions, [.pause])

        store.invalidate(endpoint: endpoint)
        try await waitUntil("system Now Playing to clear after page invalidation", interval: .milliseconds(10)) {
            driver.published.count >= 2 && driver.published.last! == nil
        }
        coordinator.stop()
        XCTAssertNil(driver.commandHandler)
    }

    func testNowPlayingProgressTicksOnlyWhilePlayingInAnActiveScene() {
        XCTAssertFalse(BrowserNowPlayingProgress.ticks(isPlaying: false, scenePhase: .active))
        XCTAssertFalse(BrowserNowPlayingProgress.ticks(isPlaying: true, scenePhase: .background))
        XCTAssertFalse(BrowserNowPlayingProgress.ticks(isPlaying: true, scenePhase: .inactive))
        XCTAssertTrue(BrowserNowPlayingProgress.ticks(isPlaying: true, scenePhase: .active))

        let reported = Date(timeIntervalSince1970: 1_800_000_000)
        let paused = BrowserMediaSessionPosition(elapsed: 30, duration: 120, rate: 0, reportedAt: reported)
        XCTAssertEqual(
            BrowserNowPlayingProgress.staticFraction(
                for: paused, isPlaying: false, at: reported.addingTimeInterval(20)),
            0.25, accuracy: 0.0001)
    }

    nonisolated private static func makeTestArtwork() -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: NSSize(width: 64, height: 64)) { _ in
            NSImage(size: NSSize(width: 64, height: 64))
        }
    }

    func testDriverCachesDecodedArtworkAndCoordinatorReusesStoreArbitration() async throws {
        let store = BrowserMediaSessionStore()
        let endpoint = SystemNowPlayingFakeEndpoint()
        let driver = BrowserMediaPlayerNowPlayingDriver(
            infoCenter: .default(),
            commandCenter: .shared(),
            artworkBuilder: { _ in Self.makeTestArtwork() }
        )
        let coordinator = BrowserSystemNowPlayingCoordinator(store: store, driver: driver)
        coordinator.start()
        defer { coordinator.stop() }

        let owner = BrowserTabRuntimeAssignment(tabID: UUID(), spaceID: UUID(), profileID: UUID())
        let artworkOne = Data(repeating: 1, count: 64)
        let artworkTwo = Data(repeating: 2, count: 64)

        store.receive(
            BrowserMediaSessionPageEvent(
                documentIdentifier: "doc",
                sequence: 1,
                location: "https://fixture.invalid/media",
                isInvalidated: false,
                hasActiveSession: true,
                title: "Track 1",
                artist: "Artist",
                album: nil,
                artworkData: artworkOne,
                playbackState: .playing,
                isAudible: true,
                isMuted: false,
                availableActions: [.pause]
            ),
            owner: owner,
            fallbackTitle: nil,
            endpoint: endpoint
        )
        try await waitUntil("initial publish") { driver.artworkDecodeCountForTesting == 1 }
        XCTAssertEqual(coordinator.arbitrationCoreCallCountForTesting, 0)

        // State change with identical artwork bytes must reuse cached MPMediaItemArtwork.
        store.receive(
            BrowserMediaSessionPageEvent(
                documentIdentifier: "doc",
                sequence: 2,
                location: "https://fixture.invalid/media",
                isInvalidated: false,
                hasActiveSession: true,
                title: "Track 1",
                artist: "Artist",
                album: nil,
                artworkData: artworkOne,
                playbackState: .paused,
                isAudible: false,
                isMuted: false,
                availableActions: [.play]
            ),
            owner: owner,
            fallbackTitle: nil,
            endpoint: endpoint
        )
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(driver.artworkDecodeCountForTesting, 1)
        XCTAssertEqual(coordinator.arbitrationCoreCallCountForTesting, 0)

        // New artwork bytes trigger one new decode.
        store.receive(
            BrowserMediaSessionPageEvent(
                documentIdentifier: "doc",
                sequence: 3,
                location: "https://fixture.invalid/media",
                isInvalidated: false,
                hasActiveSession: true,
                title: "Track 2",
                artist: "Artist",
                album: nil,
                artworkData: artworkTwo,
                playbackState: .playing,
                isAudible: true,
                isMuted: false,
                availableActions: [.pause]
            ),
            owner: owner,
            fallbackTitle: nil,
            endpoint: endpoint
        )
        try await waitUntil("new artwork decode") { driver.artworkDecodeCountForTesting == 2 }
        XCTAssertEqual(coordinator.arbitrationCoreCallCountForTesting, 0)
    }
}

@MainActor
private final class SystemNowPlayingFakeDriver: BrowserSystemNowPlayingDriving {
    private(set) var commandHandler: ((MediaSessionAction) -> Bool)?
    private(set) var published: [BrowserMediaSessionSnapshot?] = []

    func setCommandHandler(
        _ handler: ((MediaSessionAction) -> Bool)?
    ) {
        commandHandler = handler
    }

    func publish(_ session: BrowserMediaSessionSnapshot?) {
        published.append(session)
    }

    func send(_ action: MediaSessionAction) -> Bool {
        commandHandler?(action) == true
    }
}

@MainActor
private final class SystemNowPlayingFakeEndpoint: BrowserMediaSessionCommandEndpoint {
    private(set) var actions: [MediaSessionAction] = []

    func performMediaSessionAction(
        _ action: MediaSessionAction,
        documentIdentifier: String
    ) {
        actions.append(action)
    }

    func setMediaSessionMuted(
        _ muted: Bool,
        documentIdentifier: String
    ) {}
}
