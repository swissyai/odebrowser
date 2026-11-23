import AppKit
import XCTest

@testable import Ode

@MainActor
final class BrowserIdleProfileReleaseScheduleTests: XCTestCase {
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    func testReleasesIdleLoadedProfileAfterDefaultGracePeriodAndDoesNotRepeat() {
        var schedule = BrowserIdleProfileReleaseSchedule()
        let activeProfile = UUID()
        let idleProfile = UUID()

        // Both profiles begin active; then idleProfile becomes idle.
        XCTAssertEqual(
            schedule.profilesToRelease(
                among: [
                    .init(profileID: activeProfile, isShown: true, hasLivePages: true, hasActiveWork: false),
                    .init(profileID: idleProfile, isShown: false, hasLivePages: true, hasActiveWork: false),
                ],
                at: start),
            [])

        let idleStart = start.addingTimeInterval(30)
        XCTAssertEqual(
            schedule.profilesToRelease(
                among: [
                    .init(profileID: activeProfile, isShown: true, hasLivePages: true, hasActiveWork: false),
                    .init(profileID: idleProfile, isShown: false, hasLivePages: false, hasActiveWork: false),
                ],
                at: idleStart),
            [])

        XCTAssertEqual(
            schedule.profilesToRelease(
                among: [
                    .init(profileID: activeProfile, isShown: true, hasLivePages: true, hasActiveWork: false),
                    .init(profileID: idleProfile, isShown: false, hasLivePages: false, hasActiveWork: false),
                ],
                at: idleStart.addingTimeInterval(BrowserIdleProfileReleaseSchedule.defaultGracePeriod - 1)),
            [])

        XCTAssertEqual(
            schedule.profilesToRelease(
                among: [
                    .init(profileID: activeProfile, isShown: true, hasLivePages: true, hasActiveWork: false),
                    .init(profileID: idleProfile, isShown: false, hasLivePages: false, hasActiveWork: false),
                ],
                at: idleStart.addingTimeInterval(BrowserIdleProfileReleaseSchedule.defaultGracePeriod)),
            [idleProfile])

        // Already-released profile is not emitted again on subsequent ticks.
        XCTAssertEqual(
            schedule.profilesToRelease(
                among: [
                    .init(profileID: activeProfile, isShown: true, hasLivePages: true, hasActiveWork: false),
                    .init(profileID: idleProfile, isShown: false, hasLivePages: false, hasActiveWork: false),
                ],
                at: idleStart.addingTimeInterval(BrowserIdleProfileReleaseSchedule.defaultGracePeriod * 2)),
            [])
    }

    func testEfficiencyModeTightensGracePeriodToOneMinute() {
        var schedule = BrowserIdleProfileReleaseSchedule()
        let profile = UUID()
        schedule.noteLoaded(profile)

        let state = BrowserIdleProfileReleaseSchedule.ProfileState(
            profileID: profile, isShown: false, hasLivePages: false, hasActiveWork: false)

        XCTAssertEqual(schedule.profilesToRelease(among: [state], at: start, efficiencyMode: true), [])
        XCTAssertEqual(
            schedule.profilesToRelease(
                among: [state],
                at: start.addingTimeInterval(BrowserIdleProfileReleaseSchedule.efficiencyModeGracePeriod - 1),
                efficiencyMode: true),
            [])
        XCTAssertEqual(
            schedule.profilesToRelease(
                among: [state],
                at: start.addingTimeInterval(BrowserIdleProfileReleaseSchedule.efficiencyModeGracePeriod),
                efficiencyMode: true),
            [profile])
    }

    func testShownSpaceLivePagesOrActiveWorkResetsGraceTimer() {
        let cases: [(name: String, activeState: (UUID) -> BrowserIdleProfileReleaseSchedule.ProfileState)] = [
            ("shown", { .init(profileID: $0, isShown: true, hasLivePages: false, hasActiveWork: false) }),
            ("livePages", { .init(profileID: $0, isShown: false, hasLivePages: true, hasActiveWork: false) }),
            ("activeWork", { .init(profileID: $0, isShown: false, hasLivePages: false, hasActiveWork: true) }),
        ]

        for (name, makeActive) in cases {
            var schedule = BrowserIdleProfileReleaseSchedule()
            let profile = UUID()
            schedule.noteLoaded(profile)
            let idle = BrowserIdleProfileReleaseSchedule.ProfileState(
                profileID: profile, isShown: false, hasLivePages: false, hasActiveWork: false)

            XCTAssertEqual(schedule.profilesToRelease(among: [idle], at: start), [], name)
            XCTAssertEqual(
                schedule.profilesToRelease(
                    among: [makeActive(profile)], at: start.addingTimeInterval(240)),
                [], name)
            XCTAssertEqual(
                schedule.profilesToRelease(
                    among: [idle], at: start.addingTimeInterval(300)),
                [], name)
            XCTAssertEqual(
                schedule.profilesToRelease(
                    among: [idle], at: start.addingTimeInterval(400)),
                [], "\(name) must reset idle timer")
            XCTAssertEqual(
                schedule.profilesToRelease(
                    among: [idle], at: start.addingTimeInterval(300 + 300)),
                [profile], name)
        }
    }

    func testNeverLoadedProfileIsNotReleased() {
        var schedule = BrowserIdleProfileReleaseSchedule()
        let neverLoaded = UUID()
        let state = BrowserIdleProfileReleaseSchedule.ProfileState(
            profileID: neverLoaded, isShown: false, hasLivePages: false, hasActiveWork: false)

        XCTAssertEqual(schedule.profilesToRelease(among: [state], at: start), [])
        XCTAssertEqual(
            schedule.profilesToRelease(
                among: [state],
                at: start.addingTimeInterval(BrowserIdleProfileReleaseSchedule.defaultGracePeriod * 3)),
            [])
    }

    func testShownOnlySpaceWithoutLivePagesIsNotTrackedOrReleased() {
        var schedule = BrowserIdleProfileReleaseSchedule()
        let webKitOnlyProfile = UUID()

        // Showing a Space with zero live Chromium pages must not track or
        // schedule it for Chromium profile release.
        XCTAssertEqual(
            schedule.profilesToRelease(
                among: [.init(profileID: webKitOnlyProfile, isShown: true, hasLivePages: false, hasActiveWork: false)],
                at: start),
            [])
        XCTAssertTrue(schedule.trackedProfiles.isEmpty)

        let hiddenAt = start.addingTimeInterval(30)
        XCTAssertEqual(
            schedule.profilesToRelease(
                among: [.init(profileID: webKitOnlyProfile, isShown: false, hasLivePages: false, hasActiveWork: false)],
                at: hiddenAt),
            [])
        XCTAssertEqual(
            schedule.profilesToRelease(
                among: [.init(profileID: webKitOnlyProfile, isShown: false, hasLivePages: false, hasActiveWork: false)],
                at: hiddenAt.addingTimeInterval(BrowserIdleProfileReleaseSchedule.defaultGracePeriod * 2)),
            [])
        XCTAssertTrue(schedule.trackedProfiles.isEmpty)
    }

    func testReopenedProfileCanBeReleasedAgainAfterBecomingIdle() {
        var schedule = BrowserIdleProfileReleaseSchedule()
        let profile = UUID()
        let idle = BrowserIdleProfileReleaseSchedule.ProfileState(
            profileID: profile, isShown: false, hasLivePages: false, hasActiveWork: false)

        schedule.noteLoaded(profile)
        _ = schedule.profilesToRelease(among: [idle], at: start)
        XCTAssertEqual(
            schedule.profilesToRelease(
                among: [idle], at: start.addingTimeInterval(BrowserIdleProfileReleaseSchedule.defaultGracePeriod)),
            [profile])

        // Re-opening via extension load or shown Space re-arms idle release.
        schedule.noteLoaded(profile)
        let restart = start.addingTimeInterval(600)
        XCTAssertEqual(schedule.profilesToRelease(among: [idle], at: restart), [])
        XCTAssertEqual(
            schedule.profilesToRelease(
                among: [idle],
                at: restart.addingTimeInterval(BrowserIdleProfileReleaseSchedule.defaultGracePeriod)),
            [profile])
    }

    func testSidePanelHostTracksActivePageIDsAndCoreTracksPendingDataOperations() async {
        let host = BrowserExtensionSidePanelHost()
        let windowID = UUID()
        let pageID = UUID()
        BrowserExtensionSidePanelHosts.register(host, for: windowID)
        defer { BrowserExtensionSidePanelHosts.forget(windowID) }

        XCTAssertTrue(BrowserExtensionSidePanelHosts.activePageIDs.isEmpty)

        host.focus(on: pageID)
        host.present(
            BrowserExtensionSidePanelHost.Panel(
                id: "ext",
                pageID: pageID,
                title: "Ext",
                icon: nil,
                view: NSView(),
                close: {},
                follows: { _ in false }))
        XCTAssertEqual(BrowserExtensionSidePanelHosts.activePageIDs, [pageID])

        host.release(pageID)
        XCTAssertTrue(BrowserExtensionSidePanelHosts.activePageIDs.isEmpty)

        let core = OdeCore()
        XCTAssertFalse(core.hasPendingProfileDataOperations)
    }
}
