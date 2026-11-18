import Foundation
import XCTest

@testable import Ode

/// What pages play reaches history only after half a minute of playing, at
/// most every half minute while it plays, when it pauses and when its
/// session ends, and never for a tab whose history keeps nothing.
@MainActor
final class BrowserMediaPlaybackMemoryTests: XCTestCase {
    private let workspaceID = UUID()
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    func testAPagePlayedHalfAMinuteIsRememberedFromTheMediaSessionStore() throws {
        let store = BrowserMediaSessionStore()
        let endpoint = PlaybackMemoryEndpoint()
        let owner = Self.owner()
        var remembered: [RememberMediaPlayback] = []
        let memory = BrowserMediaPlaybackMemory(
            workspace: { _ in self.workspaceID }, remember: { remembered.append($0) })

        store.receive(
            Self.event(sequence: 1, playing: true, elapsed: 600, at: start), owner: owner, fallbackTitle: "Video",
            endpoint: endpoint)
        let session = try XCTUnwrap(store.session(of: owner))
        XCTAssertEqual(session.location, "https://video.example/watch/1")
        XCTAssertEqual(session.isVideo, true)
        memory.observe(store.sessions, at: start)
        memory.observe(nil, at: start.addingTimeInterval(20))
        XCTAssertTrue(remembered.isEmpty, "Twenty seconds is not enough")

        memory.observe(nil, at: start.addingTimeInterval(31))
        let played = try XCTUnwrap(remembered.first)
        XCTAssertEqual(remembered.count, 1)
        XCTAssertEqual(played.workspaceID, workspaceID)
        XCTAssertEqual(played.spaceID, owner.spaceID)
        XCTAssertEqual(played.url, "https://video.example/watch/1")
        XCTAssertEqual(played.title, "Lupin")
        XCTAssertEqual(played.isVideo, true)
        XCTAssertEqual(played.duration, 2_880)
        XCTAssertEqual(played.position, 631, accuracy: 0.5)

        memory.observe(nil, at: start.addingTimeInterval(45))
        XCTAssertEqual(remembered.count, 1, "At most every half minute while it plays")
        memory.observe(nil, at: start.addingTimeInterval(62))
        XCTAssertEqual(remembered.count, 2)

        // Pausing saves where it stopped.
        store.receive(
            Self.event(sequence: 2, playing: false, elapsed: 670, at: start.addingTimeInterval(70)), owner: owner,
            fallbackTitle: "Video", endpoint: endpoint)
        memory.observe(store.sessions, at: start.addingTimeInterval(70))
        XCTAssertEqual(remembered.count, 3)
        XCTAssertEqual(try XCTUnwrap(remembered.last).position, 670, accuracy: 0.5)

        // The tab closing ends its session, which saves once more.
        store.invalidate(owner: owner, endpoint: endpoint)
        memory.observe(store.sessions, at: start.addingTimeInterval(80))
        XCTAssertEqual(remembered.count, 4)
    }

    func testShortPlaysUntrackedWindowsAndPagesWithoutALengthAreNotRemembered() {
        var remembered: [RememberMediaPlayback] = []
        let memory = BrowserMediaPlaybackMemory(
            workspace: { _ in self.workspaceID }, remember: { remembered.append($0) })
        let short = Self.snapshot(owner: Self.owner(), playing: true, position: true)
        memory.observe([short], at: start)
        memory.observe([], at: start.addingTimeInterval(25))
        XCTAssertTrue(remembered.isEmpty, "Closed before half a minute of playing")

        let unknownLength = Self.snapshot(owner: Self.owner(), playing: true, position: false)
        memory.observe([unknownLength], at: start)
        memory.observe(nil, at: start.addingTimeInterval(40))
        XCTAssertTrue(remembered.isEmpty, "A page that gives no length has nothing to go back to")

        let privateMemory = BrowserMediaPlaybackMemory(workspace: { _ in nil }, remember: { remembered.append($0) })
        let privateSession = Self.snapshot(owner: Self.owner(), playing: true, position: true)
        privateMemory.observe([privateSession], at: start)
        privateMemory.observe(nil, at: start.addingTimeInterval(40))
        privateMemory.observe([], at: start.addingTimeInterval(41))
        XCTAssertTrue(remembered.isEmpty, "A tab whose history keeps nothing is never remembered")

        // Paused time does not count toward the half minute.
        let paused = Self.snapshot(owner: Self.owner(), playing: false, position: true)
        memory.observe([paused], at: start)
        memory.observe(nil, at: start.addingTimeInterval(120))
        memory.observe([], at: start.addingTimeInterval(121))
        XCTAssertTrue(remembered.isEmpty)
    }

    // MARK: - Fixtures

    private static func owner() -> BrowserTabRuntimeAssignment {
        BrowserTabRuntimeAssignment(tabID: UUID(), spaceID: UUID(), profileID: UUID())
    }

    private static func event(sequence: UInt64, playing: Bool, elapsed: TimeInterval, at date: Date)
        -> BrowserMediaSessionPageEvent
    {
        BrowserMediaSessionPageEvent(
            documentIdentifier: "document", sequence: sequence, location: "https://video.example/watch/1",
            isInvalidated: false, hasActiveSession: true, title: "Lupin", artist: "Part 3", album: nil,
            artworkData: nil,
            playbackState: playing ? .playing : .paused, isAudible: false, isMuted: true,
            availableActions: [.play, .pause],
            position: BrowserMediaSessionPosition(
                elapsed: elapsed, duration: 2_880, rate: playing ? 1 : 0, reportedAt: date),
            isVideo: true)
    }

    private static func snapshot(owner: BrowserTabRuntimeAssignment, playing: Bool, position: Bool)
        -> BrowserMediaSessionSnapshot
    {
        BrowserMediaSessionSnapshot(
            id: BrowserMediaSessionID(tabID: owner.tabID, documentIdentifier: "document"), owner: owner,
            ownerTitle: "Page",
            title: "Episode", artist: nil, album: nil, artworkData: nil, playbackState: playing ? .playing : .paused,
            isAudible: false, isMuted: true, availableActions: [], orderingOrdinal: 1,
            position: position
                ? BrowserMediaSessionPosition(
                    elapsed: 10, duration: 600, rate: playing ? 1 : 0, reportedAt: .distantPast)
                : nil,
            location: "https://audio.example/episode", isVideo: false)
    }
}

@MainActor
private final class PlaybackMemoryEndpoint: BrowserMediaSessionCommandEndpoint {
    func performMediaSessionAction(_ action: MediaSessionAction, documentIdentifier: String) {}
    func setMediaSessionMuted(_ muted: Bool, documentIdentifier: String) {}
}
