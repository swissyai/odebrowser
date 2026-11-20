import AppKit
import Foundation
import SwiftUI
import XCTest
import os

@testable import Ode

@MainActor
final class BrowserMediaSessionTests: XCTestCase {
    func testMetadataPlaybackAndActionsUpdateOneStableSession() {
        let store = BrowserMediaSessionStore()
        let endpoint = FakeMediaSessionEndpoint()
        let owner = assignment()

        store.receive(
            event(
                document: "document-a",
                sequence: 1,
                title: "First title",
                playback: .paused,
                actions: [.play]
            ),
            owner: owner,
            fallbackTitle: nil,
            endpoint: endpoint
        )
        let ordinal = store.sessions.first?.orderingOrdinal

        store.receive(
            event(
                document: "document-a",
                sequence: 2,
                title: "Second title",
                artist: "Artist",
                playback: .playing,
                audible: false,
                actions: [.pause, .nextTrack]
            ),
            owner: owner,
            fallbackTitle: nil,
            endpoint: endpoint
        )

        XCTAssertEqual(store.sessions.count, 1)
        XCTAssertEqual(store.sessions[0].title, "Second title")
        XCTAssertEqual(store.sessions[0].artist, "Artist")
        XCTAssertEqual(store.sessions[0].playbackState, .playing)
        XCTAssertFalse(
            store.sessions[0].isAudible,
            "Playback truth is independent of audibility."
        )
        XCTAssertEqual(store.sessions[0].availableActions, [.pause, .nextTrack])
        XCTAssertEqual(store.sessions[0].orderingOrdinal, ordinal)
    }

    func testStaleEventsCannotOverwriteOrResurrectRetiredDocuments() {
        let store = BrowserMediaSessionStore()
        let endpoint = FakeMediaSessionEndpoint()
        let owner = assignment()

        store.receive(
            event(document: "old", sequence: 2, title: "Current"),
            owner: owner,
            fallbackTitle: nil,
            endpoint: endpoint
        )
        store.receive(
            event(document: "old", sequence: 1, title: "Stale"),
            owner: owner,
            fallbackTitle: nil,
            endpoint: endpoint
        )
        XCTAssertEqual(store.sessions.first?.title, "Current")

        store.receive(
            event(document: "new", sequence: 1, title: "New document"),
            owner: owner,
            fallbackTitle: nil,
            endpoint: endpoint
        )
        store.receive(
            event(document: "old", sequence: 3, title: "Zombie"),
            owner: owner,
            fallbackTitle: nil,
            endpoint: endpoint
        )

        XCTAssertEqual(store.sessions.map(\.title), ["New document"])
    }

    func testNavigationProcessAndTabCleanupInvalidateOnlyTheOwningEndpoint() {
        let store = BrowserMediaSessionStore()
        let endpointA = FakeMediaSessionEndpoint()
        let endpointB = FakeMediaSessionEndpoint()
        let profileID = UUID()
        let ownerA = assignment(profileID: profileID)
        let ownerB = assignment(profileID: profileID)
        store.receive(
            event(document: "a", sequence: 1, title: "A"),
            owner: ownerA,
            fallbackTitle: nil,
            endpoint: endpointA
        )
        store.receive(
            event(document: "b", sequence: 1, title: "B"),
            owner: ownerB,
            fallbackTitle: nil,
            endpoint: endpointB
        )

        store.invalidate(endpoint: endpointA)
        XCTAssertEqual(store.sessions.map(\.owner), [ownerB])

        store.receive(
            event(document: "a", sequence: 2, title: "Zombie A"),
            owner: ownerA,
            fallbackTitle: nil,
            endpoint: endpointA
        )
        XCTAssertEqual(store.sessions.map(\.owner), [ownerB])

        store.invalidate(owner: ownerB, endpoint: endpointB)
        XCTAssertTrue(store.sessions.isEmpty)
    }

    func testActionsRouteOnlyWhenExposedByTheExactLiveSession() {
        let store = BrowserMediaSessionStore()
        let endpoint = FakeMediaSessionEndpoint()
        let owner = assignment()
        store.receive(
            event(
                document: "document",
                sequence: 1,
                title: "Track",
                playback: .playing,
                actions: [.pause]
            ),
            owner: owner,
            fallbackTitle: nil,
            endpoint: endpoint
        )
        let widgetID = BrowserSidebarWidgetID(
            kindID: .nowPlaying,
            instanceID: store.sessions[0].id.id
        )

        store.perform(.play, on: widgetID)
        store.perform(.pause, on: widgetID)
        store.perform(
            .pause,
            on: BrowserSidebarWidgetID(
                kindID: .nowPlaying,
                instanceID: "another-document"
            )
        )

        XCTAssertEqual(endpoint.actions, [.pause])
        XCTAssertEqual(endpoint.documentIdentifiers, ["document"])
    }

    func testMuteControlRoutesTheInverseStateOnlyForObservedPlayback() async {
        let store = BrowserMediaSessionStore()
        let endpoint = FakeMediaSessionEndpoint()
        let owner = assignment()

        store.receive(
            event(
                document: "document",
                sequence: 1,
                title: "Metadata only",
                playback: .none
            ),
            owner: owner,
            fallbackTitle: nil,
            endpoint: endpoint
        )
        let widgetID = BrowserSidebarWidgetID(
            kindID: .nowPlaying,
            instanceID: store.sessions[0].id.id
        )
        store.perform(.toggleMute, on: widgetID)
        XCTAssertTrue(
            endpoint.mutedRequests.isEmpty,
            "A page that advertises metadata without playback has nothing to mute."
        )

        store.receive(
            event(
                document: "document",
                sequence: 2,
                title: "Playing",
                playback: .playing,
                actions: [.pause]
            ),
            owner: owner,
            fallbackTitle: nil,
            endpoint: endpoint
        )
        var iterator = store.events().makeAsyncIterator()
        let published = await iterator.next() ?? []
        XCTAssertEqual(published.count, 1)
        XCTAssertTrue(
            published[0].availableActions.contains(.toggleMute),
            "Observed playback publishes the widget's volume control."
        )
        XCTAssertFalse(store.sessions[0].isMuted)

        store.perform(.toggleMute, on: widgetID)
        XCTAssertEqual(
            endpoint.mutedRequests,
            [true],
            "Toggling an unmuted session asks the page to mute."
        )

        store.receive(
            event(
                document: "document",
                sequence: 3,
                title: "Playing",
                playback: .playing,
                muted: true,
                actions: [.pause]
            ),
            owner: owner,
            fallbackTitle: nil,
            endpoint: endpoint
        )
        XCTAssertTrue(store.sessions[0].isMuted)
        store.perform(.toggleMute, on: widgetID)
        XCTAssertEqual(endpoint.mutedRequests, [true, false])
    }

    func testDismissingHidesTheCardUntilTheTabStartsPlayingAgain() async {
        let store = BrowserMediaSessionStore()
        let endpoint = FakeMediaSessionEndpoint()
        let owner = assignment()
        var iterator = store.events().makeAsyncIterator()
        _ = await iterator.next()

        store.receive(
            event(
                document: "document",
                sequence: 1,
                title: "Track",
                playback: .paused,
                actions: [.play]
            ),
            owner: owner,
            fallbackTitle: nil,
            endpoint: endpoint
        )
        let widgetID = BrowserSidebarWidgetID(
            kindID: .nowPlaying,
            instanceID: store.sessions[0].id.id
        )
        var published = await iterator.next() ?? []
        XCTAssertEqual(published.count, 1)
        XCTAssertTrue(
            published[0].availableActions.contains(.dismissMediaSession),
            "Every now-playing card can be hidden."
        )

        store.perform(.dismissMediaSession, on: widgetID)
        published = await iterator.next() ?? []
        XCTAssertTrue(published.isEmpty, "Dismissing withholds the card.")
        XCTAssertEqual(
            store.sessions.count,
            1,
            "The session itself keeps running; only its card is withheld."
        )

        store.receive(
            event(
                document: "document",
                sequence: 2,
                title: "Track",
                playback: .paused,
                actions: [.play]
            ),
            owner: owner,
            fallbackTitle: nil,
            endpoint: endpoint
        )
        XCTAssertEqual(
            store.sessions[0].title,
            "Track",
            "Ordinary updates to a hidden session do not bring its card back."
        )

        store.receive(
            event(
                document: "document",
                sequence: 3,
                title: "Track",
                playback: .playing,
                actions: [.pause]
            ),
            owner: owner,
            fallbackTitle: nil,
            endpoint: endpoint
        )
        published = await iterator.next() ?? []
        XCTAssertEqual(
            published.count,
            1,
            "Playing again from a non-playing state brings the card back."
        )
    }

    func testDismissalRecordsAreDroppedWhenTheSessionGoesAway() async {
        let store = BrowserMediaSessionStore()
        let endpoint = FakeMediaSessionEndpoint()
        let owner = assignment()

        store.receive(
            event(document: "document", sequence: 1, title: "Track", playback: .playing),
            owner: owner,
            fallbackTitle: nil,
            endpoint: endpoint
        )
        store.perform(
            .dismissMediaSession,
            on: BrowserSidebarWidgetID(
                kindID: .nowPlaying,
                instanceID: store.sessions[0].id.id
            )
        )
        XCTAssertTrue(store.widgetInstances.isEmpty)

        store.invalidate(endpoint: endpoint)
        XCTAssertTrue(store.sessions.isEmpty)

        // The same tab and document identifier reappearing is a new session, and
        // a stale dismissal must not hide it.
        let revived = assignment(profileID: owner.profileID)
        store.receive(
            event(document: "document", sequence: 1, title: "Track", playback: .playing),
            owner: revived,
            fallbackTitle: nil,
            endpoint: endpoint
        )
        XCTAssertEqual(
            store.widgetInstances.count,
            1,
            "Dismissal records do not outlive the session they belong to."
        )
    }

    func testDecoderBoundsTextArtworkAndRecognizedActions() throws {
        let imageData = Data(repeating: 7, count: 64)
        let decoded = try XCTUnwrap(
            BrowserMediaSessionPageEventDecoder.decode([
                "version": 1,
                "documentIdentifier": "document",
                "sequence": 1,
                "location": "https://fixture.invalid/media",
                "active": true,
                "title": "Track",
                "artist": String(repeating: "a", count: 513),
                "artworkDataURL": "data:image/png;base64,\(imageData.base64EncodedString())",
                "playbackState": "paused",
                "audible": false,
                "muted": true,
                "actions": ["play", "seekto", "nexttrack"],
            ])
        )

        XCTAssertEqual(decoded.artworkData, imageData)
        XCTAssertNil(decoded.artist)
        XCTAssertEqual(decoded.availableActions, [.play, .nextTrack])
        XCTAssertTrue(decoded.isMuted)
        XCTAssertFalse(
            try XCTUnwrap(
                BrowserMediaSessionPageEventDecoder.decode([
                    "version": 1,
                    "documentIdentifier": "document",
                    "sequence": 1,
                    "location": "https://fixture.invalid/media",
                    "active": true,
                    "playbackState": "paused",
                ])
            ).isMuted,
            "A payload without a mute flag never reports a muted page."
        )

        let oversized = Data(
            repeating: 1,
            count: BrowserMediaSessionPageEventDecoder.maximumArtworkBytes + 1
        )
        XCTAssertNil(
            BrowserMediaSessionPageEventDecoder.artworkData(
                fromDataURL: "data:image/png;base64,\(oversized.base64EncodedString())"
            )
        )
        XCTAssertNil(
            BrowserMediaSessionPageEventDecoder.artworkData(
                fromDataURL: "https://private.example/artwork.png"
            ),
            "Ode must not refetch page artwork across WebKit security boundaries."
        )
    }

    func testUnchangedArtworkAndEquivalentTicksSkipCoreCallsAndPreserveArtwork() throws {
        let store = BrowserMediaSessionStore()
        let endpoint = FakeMediaSessionEndpoint()
        let owner = assignment()
        let artwork = Data(repeating: 9, count: 64)
        let start = Date(timeIntervalSince1970: 1_800_000_000)

        let first = try XCTUnwrap(
            BrowserMediaSessionPageEventDecoder.decode(
                [
                    "version": 1,
                    "documentIdentifier": "doc-1",
                    "sequence": 1,
                    "location": "https://fixture.invalid/media",
                    "active": true,
                    "title": "Track",
                    "artworkDataURL": "data:image/png;base64,\(artwork.base64EncodedString())",
                    "playbackState": "playing",
                    "audible": true,
                    "muted": false,
                    "actions": ["play", "pause"],
                    "position": ["elapsed": 10.0, "duration": 120.0, "rate": 1.0],
                ],
                at: start
            )
        )
        store.receive(first, owner: owner, fallbackTitle: nil, endpoint: endpoint)
        XCTAssertEqual(store.reportCoreCallCountForTesting, 1)
        XCTAssertEqual(store.arbitrationCoreCallCountForTesting, 1)
        XCTAssertEqual(store.sessions.first?.artworkData, artwork)

        // Materially unchanged tick with advancing elapsed within drift tolerance skips all core calls.
        let second = try XCTUnwrap(
            BrowserMediaSessionPageEventDecoder.decode(
                [
                    "version": 1,
                    "documentIdentifier": "doc-1",
                    "sequence": 2,
                    "location": "https://fixture.invalid/media",
                    "active": true,
                    "title": "Track",
                    "artworkUnchanged": true,
                    "playbackState": "playing",
                    "audible": true,
                    "muted": false,
                    "actions": ["play", "pause"],
                    "position": ["elapsed": 10.2, "duration": 120.0, "rate": 1.0],
                ],
                at: start.addingTimeInterval(0.2)
            )
        )
        store.receive(second, owner: owner, fallbackTitle: nil, endpoint: endpoint)
        XCTAssertEqual(store.reportCoreCallCountForTesting, 1)
        XCTAssertEqual(store.arbitrationCoreCallCountForTesting, 1)
        XCTAssertEqual(store.sessions.first?.artworkData, artwork)

        // Title change with unchanged artwork preserves artwork and skips arbitration core call.
        let third = try XCTUnwrap(
            BrowserMediaSessionPageEventDecoder.decode(
                [
                    "version": 1,
                    "documentIdentifier": "doc-1",
                    "sequence": 3,
                    "location": "https://fixture.invalid/media",
                    "active": true,
                    "title": "Next Track",
                    "artworkUnchanged": true,
                    "playbackState": "playing",
                    "audible": true,
                    "muted": false,
                    "actions": ["play", "pause"],
                    "position": ["elapsed": 10.3, "duration": 120.0, "rate": 1.0],
                ],
                at: start.addingTimeInterval(0.3)
            )
        )
        store.receive(third, owner: owner, fallbackTitle: nil, endpoint: endpoint)
        XCTAssertEqual(store.reportCoreCallCountForTesting, 2)
        XCTAssertEqual(store.arbitrationCoreCallCountForTesting, 1)
        XCTAssertEqual(store.sessions.first?.title, "Next Track")
        XCTAssertEqual(store.sessions.first?.artworkData, artwork)
    }

    func testTabStatusObservationIsolatesUnrelatedTabs() {
        let store = BrowserMediaSessionStore()
        let endpoint = FakeMediaSessionEndpoint()
        let ownerA = assignment()
        let ownerB = assignment()

        let ownerBInvalidations = OSAllocatedUnfairLock(initialState: 0)
        let ownerAInvalidations = OSAllocatedUnfairLock(initialState: 0)
        withObservationTracking {
            _ = store.session(of: ownerB)
        } onChange: {
            ownerBInvalidations.withLock { $0 += 1 }
        }
        withObservationTracking {
            _ = store.session(of: ownerA)
        } onChange: {
            ownerAInvalidations.withLock { $0 += 1 }
        }

        store.receive(
            event(document: "doc-a", sequence: 1, title: "Title A", playback: .playing, audible: true),
            owner: ownerA,
            fallbackTitle: nil,
            endpoint: endpoint
        )
        XCTAssertEqual(ownerAInvalidations.withLock { $0 }, 1)
        XCTAssertEqual(
            ownerBInvalidations.withLock { $0 },
            0,
            "Publishing ownerA must not invalidate ownerB's row."
        )

        let ownerATitleChangeInvalidations = OSAllocatedUnfairLock(initialState: 0)
        withObservationTracking {
            _ = store.session(of: ownerA)
        } onChange: {
            ownerATitleChangeInvalidations.withLock { $0 += 1 }
        }
        store.receive(
            event(document: "doc-a", sequence: 2, title: "Title A2", playback: .playing, audible: true),
            owner: ownerA,
            fallbackTitle: nil,
            endpoint: endpoint
        )
        XCTAssertEqual(
            ownerATitleChangeInvalidations.withLock { $0 },
            0,
            "Title-only updates with identical audio status must not redraw tab-status badges."
        )
    }

    func testTabStatusBadgeHostTracksFaviconBoundsOnlyWhileActive() throws {
        struct ProbeView: View {
            let tab: BrowserTabStatusSource
            let onTargetChange: (TabFaviconBoundsTarget?) -> Void

            var body: some View {
                ProbeChild(onTargetChange: onTargetChange)
                    .frame(width: 200, height: 32)
                    .modifier(BrowserTabStatusBadgeHost(tab: tab, anchor: .favicon))
            }
        }

        struct ProbeChild: View {
            let onTargetChange: (TabFaviconBoundsTarget?) -> Void
            @Environment(\.tabFaviconBoundsTarget) private var boundsTarget

            var body: some View {
                Color.clear
                    .frame(width: 16, height: 16)
                    .background {
                        if let boundsTarget {
                            Color.clear.onGeometryChange(for: CGRect.self) { proxy in
                                proxy.frame(in: TabFaviconCoordinateSpace.space)
                            } action: { frame in
                                boundsTarget.rect = frame
                            }
                        }
                    }
                    .onChange(of: boundsTarget != nil, initial: true) { _, _ in
                        onTargetChange(boundsTarget)
                    }
            }
        }

        let store = BrowserStore(
            seed: SessionState.Seed(
                spaces: [
                    SpaceState.Seed(
                        name: "Space", symbol: "globe", accent: .indigo, folders: [],
                        tabs: [TabState.Seed.startPage()])
                ]))
        let space = try XCTUnwrap(store.shownSpace)
        let tab = try XCTUnwrap(store.shownTab)
        let mediaStore = BrowserMediaSessionStore()
        let baseContext = try XCTUnwrap(store.sidebarListContext(for: space.id))
        var pageAccess = baseContext.pageAccess
        pageAccess.mediaSession = { assignment in
            mediaStore.session(of: assignment)
        }
        let context = BrowserSidebarListContext(
            space: baseContext.space, window: baseContext.window, favicons: baseContext.favicons,
            browser: baseContext.browser, spaceAccess: baseContext.spaceAccess,
            pageAccess: pageAccess, tabActions: baseContext.tabActions,
            capabilities: baseContext.capabilities,
            select: baseContext.select)
        let source = BrowserTabStatusSource(tabID: tab.id, context: context, canAct: { true })

        var observedTargets: [TabFaviconBoundsTarget?] = []
        let hostingView = NSHostingView(rootView: ProbeView(tab: source) { observedTargets.append($0) })
        hostingView.frame = CGRect(x: 0, y: 0, width: 200, height: 32)
        let window = NSWindow(
            contentRect: CGRect(x: -10000, y: -10000, width: 200, height: 32),
            styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hostingView
        defer {
            window.contentView = nil
            window.close()
        }
        hostingView.layoutSubtreeIfNeeded()

        XCTAssertEqual(observedTargets.count, 1)
        XCTAssertNil(observedTargets.last ?? nil, "Idle tabs must not attach a favicon bounds tracker.")

        mediaStore.receive(
            event(document: "doc-badge", sequence: 1, title: "Audio", playback: .playing, audible: true),
            owner: BrowserTabRuntimeAssignment(tabID: tab.id, spaceID: space.id, profileID: space.profileID),
            fallbackTitle: nil,
            endpoint: FakeMediaSessionEndpoint()
        )
        hostingView.rootView = ProbeView(tab: source) { observedTargets.append($0) }
        hostingView.layoutSubtreeIfNeeded()

        let activeTarget = try XCTUnwrap(observedTargets.last ?? nil)
        XCTAssertEqual(activeTarget.rect?.size, CGSize(width: 16, height: 16))
    }

    private func assignment(profileID: UUID = UUID()) -> BrowserTabRuntimeAssignment {
        BrowserTabRuntimeAssignment(
            tabID: UUID(),
            spaceID: UUID(),
            profileID: profileID
        )
    }

    private func event(
        document: String,
        sequence: UInt64,
        title: String?,
        artist: String? = nil,
        playback: BrowserMediaSessionPlaybackState = .paused,
        audible: Bool = false,
        muted: Bool = false,
        actions: Set<MediaSessionAction> = [.play, .pause]
    ) -> BrowserMediaSessionPageEvent {
        BrowserMediaSessionPageEvent(
            documentIdentifier: document,
            sequence: sequence,
            location: "https://fixture.invalid/media",
            isInvalidated: false,
            hasActiveSession: true,
            title: title,
            artist: artist,
            album: nil,
            artworkData: nil,
            playbackState: playback,
            isAudible: audible,
            isMuted: muted,
            availableActions: actions
        )
    }
}

@MainActor
private final class FakeMediaSessionEndpoint: BrowserMediaSessionCommandEndpoint {
    private(set) var actions: [MediaSessionAction] = []
    private(set) var documentIdentifiers: [String] = []
    private(set) var mutedRequests: [Bool] = []

    func performMediaSessionAction(
        _ action: MediaSessionAction,
        documentIdentifier: String
    ) {
        actions.append(action)
        documentIdentifiers.append(documentIdentifier)
    }

    func setMediaSessionMuted(
        _ muted: Bool,
        documentIdentifier: String
    ) {
        mutedRequests.append(muted)
        documentIdentifiers.append(documentIdentifier)
    }
}
