import Foundation
import XCTest

@testable import Ode

/// What pages play reaches history only after half a minute of the person's
/// own playing of one piece of media at least a minute long: with sound, or
/// started or controlled on the page, while the engine sees media play. It
/// saves then, at most every half minute while it plays, when it pauses,
/// moves on or ends, writes at most every five seconds, and never for a tab
/// whose history keeps nothing.
@MainActor
final class BrowserMediaPlaybackMemoryTests: XCTestCase {
    private let workspaceID = UUID()
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    func testMediaWithSoundIsRememberedFromTheMediaSessionStore() throws {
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
        XCTAssertEqual(session.isAudible, true)
        memory.observe(store.sessions, at: start)
        memory.observe(nil, at: start.addingTimeInterval(20))
        XCTAssertTrue(remembered.isEmpty, "Twenty seconds is not enough")

        memory.observe(nil, at: start.addingTimeInterval(31))
        let played = try XCTUnwrap(remembered.first)
        XCTAssertEqual(remembered.count, 1)
        XCTAssertEqual(played.workspaceID, workspaceID)
        XCTAssertEqual(played.spaceID, owner.spaceID)
        XCTAssertEqual(played.tabID, owner.tabID)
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

    func testMutedMediaCountsOnlyOnceThePersonStartedOrControlledIt() throws {
        var remembered: [RememberMediaPlayback] = []
        let memory = BrowserMediaPlaybackMemory(
            workspace: { _ in self.workspaceID }, remember: { remembered.append($0) })

        // A muted autoplaying preview nobody touched counts nothing.
        let preview = Self.snapshot(owner: Self.owner(), playing: true, audible: false, engaged: false)
        memory.observe([preview], at: start)
        memory.observe(nil, at: start.addingTimeInterval(120))
        memory.observe([], at: start.addingTimeInterval(121))
        XCTAssertTrue(remembered.isEmpty, "A muted video nobody touched is a preview")

        // The same video, once the person clicked to play it, counts.
        let clicked = Self.snapshot(owner: Self.owner(), playing: true, audible: false, engaged: true)
        memory.observe([clicked], at: start)
        memory.observe(nil, at: start.addingTimeInterval(31))
        XCTAssertEqual(remembered.count, 1)
        XCTAssertEqual(try XCTUnwrap(remembered.first).tabID, clicked.owner.tabID)
    }

    func testShortMediaPausedTimeUntrackedTabsAndPagesWithoutMediaAreNotRemembered() {
        var remembered: [RememberMediaPlayback] = []
        let memory = BrowserMediaPlaybackMemory(
            workspace: { _ in self.workspaceID }, remember: { remembered.append($0) })

        let closedEarly = Self.snapshot(owner: Self.owner(), playing: true)
        memory.observe([closedEarly], at: start)
        memory.observe([], at: start.addingTimeInterval(25))
        XCTAssertTrue(remembered.isEmpty, "Closed before half a minute of playing")

        let clip = Self.snapshot(owner: Self.owner(), playing: true, duration: 45)
        memory.observe([clip], at: start)
        memory.observe(nil, at: start.addingTimeInterval(40))
        memory.observe([], at: start.addingTimeInterval(41))
        XCTAssertTrue(remembered.isEmpty, "A clip shorter than a minute")

        let unknownLength = Self.snapshot(owner: Self.owner(), playing: true, duration: nil)
        memory.observe([unknownLength], at: start)
        memory.observe(nil, at: start.addingTimeInterval(40))
        memory.observe([], at: start.addingTimeInterval(41))
        XCTAssertTrue(remembered.isEmpty, "A page that gives no length has nothing to go back to")

        let paused = Self.snapshot(owner: Self.owner(), playing: false)
        memory.observe([paused], at: start)
        memory.observe(nil, at: start.addingTimeInterval(120))
        memory.observe([], at: start.addingTimeInterval(121))
        XCTAssertTrue(remembered.isEmpty, "Paused time does not count")

        let privateMemory = BrowserMediaPlaybackMemory(workspace: { _ in nil }, remember: { remembered.append($0) })
        let privateSession = Self.snapshot(owner: Self.owner(), playing: true)
        privateMemory.observe([privateSession], at: start)
        privateMemory.observe(nil, at: start.addingTimeInterval(40))
        privateMemory.observe([], at: start.addingTimeInterval(41))
        XCTAssertTrue(remembered.isEmpty, "A tab whose history keeps nothing is never remembered")

        // A page that says it plays while its engine sees no media counts
        // nothing, however long it says so.
        let saying = Self.snapshot(owner: Self.owner(), playing: true)
        memory.enginePlays = { $0 == saying.owner ? false : nil }
        memory.observe([saying], at: start)
        memory.observe(nil, at: start.addingTimeInterval(120))
        memory.observe([], at: start.addingTimeInterval(121))
        XCTAssertTrue(remembered.isEmpty, "A page with no media of its own is never remembered")
    }

    func testEachPieceOfMediaNeedsItsOwnHalfMinute() throws {
        var remembered: [RememberMediaPlayback] = []
        let memory = BrowserMediaPlaybackMemory(
            workspace: { _ in self.workspaceID }, remember: { remembered.append($0) })
        let owner = Self.owner()
        let first = Self.snapshot(owner: owner, playing: true, title: "First", location: "https://video.example/1")
        memory.observe([first], at: start)
        memory.observe(nil, at: start.addingTimeInterval(35))
        XCTAssertEqual(remembered.map(\.title), ["First"])

        // The page moves on to the next video in place, which counts from
        // nothing; the first is saved as it stood.
        let second = Self.snapshot(owner: owner, playing: true, title: "Second", location: "https://video.example/2")
        memory.observe([second], at: start.addingTimeInterval(40))
        memory.observe(nil, at: start.addingTimeInterval(60))
        memory.observe(nil, at: start.addingTimeInterval(65))
        XCTAssertEqual(remembered.map(\.title), ["First", "First"], "Twenty-five seconds of the second is not enough")
        memory.observe(nil, at: start.addingTimeInterval(71))
        XCTAssertEqual(remembered.map(\.title), ["First", "First", "Second"])
        XCTAssertEqual(remembered.last?.url, "https://video.example/2")

        // A title that only arrives is the same video becoming named.
        let unnamed = Self.snapshot(owner: Self.owner(), playing: true, title: nil)
        let named = Self.snapshot(owner: unnamed.owner, playing: true, title: "Named")
        memory.observe([unnamed], at: start.addingTimeInterval(100))
        remembered = []
        memory.observe([named], at: start.addingTimeInterval(110))
        memory.observe(nil, at: start.addingTimeInterval(131))
        XCTAssertEqual(remembered.map(\.title), ["Named"])
    }

    func testAPageThatTogglesItsStateWritesAtMostEveryFiveSeconds() throws {
        var remembered: [RememberMediaPlayback] = []
        let memory = BrowserMediaPlaybackMemory(
            workspace: { _ in self.workspaceID }, remember: { remembered.append($0) })
        let owner = Self.owner()
        memory.observe([Self.snapshot(owner: owner, playing: true)], at: start)
        memory.observe(nil, at: start.addingTimeInterval(31))
        XCTAssertEqual(remembered.count, 1)

        // Ten toggles in four seconds write nothing more until five seconds
        // have passed, then the latest state, which is paused.
        for step in 0..<10 {
            let at = start.addingTimeInterval(31.2 + Double(step) * 0.4)
            memory.observe([Self.snapshot(owner: owner, playing: step % 2 == 0, elapsed: 100 + Double(step))], at: at)
        }
        XCTAssertEqual(remembered.count, 1)
        memory.observe(nil, at: start.addingTimeInterval(36.1))
        XCTAssertEqual(remembered.count, 2)
        XCTAssertEqual(try XCTUnwrap(remembered.last).position, 109, accuracy: 0.5)
        memory.observe(nil, at: start.addingTimeInterval(45))
        XCTAssertEqual(remembered.count, 2)
    }

    func testClosingATabSavesWhereItStoppedAfterTheTabLeftItsSpace() throws {
        var remembered: [RememberMediaPlayback] = []
        var open = true
        let memory = BrowserMediaPlaybackMemory(
            workspace: { _ in open ? self.workspaceID : nil }, remember: { remembered.append($0) })
        let page = Self.snapshot(owner: Self.owner(), playing: true)
        memory.observe([page], at: start)
        memory.observe(nil, at: start.addingTimeInterval(31))
        XCTAssertEqual(remembered.count, 1)

        // The tab closes: it has left its Space when its session ends.
        open = false
        memory.observe([], at: start.addingTimeInterval(40))
        XCTAssertEqual(remembered.count, 2)
        XCTAssertEqual(try XCTUnwrap(remembered.last).workspaceID, workspaceID)
    }

    func testPagesClosingTogetherAreEachWrittenAtOnce() {
        var remembered: [RememberMediaPlayback] = []
        let memory = BrowserMediaPlaybackMemory(
            workspace: { _ in self.workspaceID }, remember: { remembered.append($0) })
        let pages = (0..<3).map { _ in Self.snapshot(owner: Self.owner(), playing: true) }
        memory.observe(pages, at: start)
        memory.observe(nil, at: start.addingTimeInterval(31))
        XCTAssertEqual(remembered.count, 3, "Each page writes in its own time")

        // Their tabs close a moment later: each page's last write was under
        // five seconds ago, so each waits its own five seconds, then all go.
        memory.observe([], at: start.addingTimeInterval(33))
        XCTAssertEqual(remembered.count, 3)
        memory.observe(nil, at: start.addingTimeInterval(36.5))
        XCTAssertEqual(remembered.count, 6)
        XCTAssertEqual(Set(remembered.suffix(3).map(\.tabID)), Set(pages.map(\.owner.tabID)))
    }

    func testTheAppRemembersOnlyThePersistentSessionsOwnTabs() throws {
        let application = try BrowserMacApplication()
        let browser = application.browser
        let space = try XCTUnwrap(browser.shownSpace)
        let tabID = try XCTUnwrap(browser.openNewTab(url: URL(string: "https://video.example/watch/1")!, in: space.id))
        let owner = BrowserTabRuntimeAssignment(tabID: tabID, spaceID: space.id, profileID: space.profileID)
        XCTAssertEqual(application.playbackMemory.workspace(of: owner), browser.family.workspaceID)

        let privateBrowser = application.privateBrowser
        let privateTabID = try XCTUnwrap(privateBrowser.openNewTab(url: URL(string: "https://video.example/watch/2")!))
        let privateSpace = try XCTUnwrap(privateBrowser.shownSpace)
        let privateOwner = BrowserTabRuntimeAssignment(
            tabID: privateTabID, spaceID: privateSpace.id, profileID: privateSpace.profileID)
        XCTAssertNil(application.playbackMemory.workspace(of: privateOwner), "A private window's tab")

        // A tab the persistent Space does not hold, as a Blank Window's,
        // which shares the Space's identity.
        let borrowed = BrowserTabRuntimeAssignment(tabID: UUID(), spaceID: space.id, profileID: space.profileID)
        XCTAssertNil(application.playbackMemory.workspace(of: borrowed), "A tab the Space does not hold")
    }

    func testTickingRunsOnlyWhileASessionIsCounting() async throws {
        let store = BrowserMediaSessionStore()
        let endpoint = PlaybackMemoryEndpoint()
        let owner = Self.owner()
        let memory = BrowserMediaPlaybackMemory(
            tickInterval: .milliseconds(20), workspace: { _ in self.workspaceID }, remember: { _ in })

        memory.start(following: store)
        defer { memory.stop() }
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertFalse(memory.isTicking, "Idle media tracker must not tick with no sessions")

        store.receive(
            Self.event(sequence: 1, playing: false, elapsed: 10, at: start), owner: owner, fallbackTitle: "Video",
            endpoint: endpoint)
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertFalse(memory.isTicking, "Paused session must not start the ticking task")

        store.receive(
            Self.event(sequence: 2, playing: true, elapsed: 10, at: start.addingTimeInterval(1)), owner: owner,
            fallbackTitle: "Video", endpoint: endpoint)
        try await waitUntil("ticking starts once a session is counting", interval: .milliseconds(10)) {
            memory.isTicking
        }

        store.receive(
            Self.event(sequence: 3, playing: false, elapsed: 15, at: start.addingTimeInterval(5)), owner: owner,
            fallbackTitle: "Video", endpoint: endpoint)
        try await waitUntil("ticking stops once the session pauses", interval: .milliseconds(10)) {
            !memory.isTicking
        }

        store.receive(
            Self.event(sequence: 4, playing: true, elapsed: 15, at: start.addingTimeInterval(6)), owner: owner,
            fallbackTitle: "Video", endpoint: endpoint)
        try await waitUntil("ticking resumes when playback resumes", interval: .milliseconds(10)) {
            memory.isTicking
        }

        store.invalidate(owner: owner, endpoint: endpoint)
        try await waitUntil("ticking stops once the session ends", interval: .milliseconds(10)) {
            !memory.isTicking
        }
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
            playbackState: playing ? .playing : .paused, isAudible: playing, isMuted: false,
            availableActions: [.play, .pause],
            position: BrowserMediaSessionPosition(
                elapsed: elapsed, duration: 2_880, rate: playing ? 1 : 0, reportedAt: date),
            isVideo: true, isEngaged: false)
    }

    private static func snapshot(
        owner: BrowserTabRuntimeAssignment, playing: Bool, audible: Bool = true, engaged: Bool = false,
        duration: TimeInterval? = 600, elapsed: TimeInterval = 10, title: String? = "Episode",
        location: String = "https://audio.example/episode"
    ) -> BrowserMediaSessionSnapshot {
        BrowserMediaSessionSnapshot(
            id: BrowserMediaSessionID(tabID: owner.tabID, documentIdentifier: "document"), owner: owner,
            ownerTitle: "Page",
            title: title, artist: nil, album: nil, artworkData: nil, playbackState: playing ? .playing : .paused,
            isAudible: playing && audible, isMuted: !audible, availableActions: [], orderingOrdinal: 1,
            position: duration.map {
                BrowserMediaSessionPosition(elapsed: elapsed, duration: $0, rate: 0, reportedAt: .distantPast)
            },
            location: location, isVideo: false, isEngaged: engaged)
    }
}

@MainActor
private final class PlaybackMemoryEndpoint: BrowserMediaSessionCommandEndpoint {
    func performMediaSessionAction(_ action: MediaSessionAction, documentIdentifier: String) {}
    func setMediaSessionMuted(_ muted: Bool, documentIdentifier: String) {}
}
