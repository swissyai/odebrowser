import XCTest

@testable import Ode

/// When a hidden tab's page sleeps: the default delay and the person's own,
/// the protected most recent tabs, the shorter delay in a Space no window
/// shows, and the holds that keep a page loaded whatever the timer says.
final class BrowserTabSleepScheduleTests: XCTestCase {
    private typealias Tab = BrowserTabSleepSchedule.Tab

    private let shownSpace = UUID()
    private let parkedSpace = UUID()
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    func testAnUnsetPreferenceSleepsAfterFifteenMinutesAndAStoredChoiceKeepsItsDelay() throws {
        XCTAssertEqual(SleepingTabsPreference.defaultValue, 15)
        XCTAssertTrue(SleepingTabsPreference.choices.contains(15))
        let unset = try XCTUnwrap(BrowserTabSleepSchedule(stored: nil, shownSpaceIDs: [shownSpace]))
        XCTAssertEqual(unset.delay, 15 * 60)
        let kept = try XCTUnwrap(BrowserTabSleepSchedule(stored: 30, shownSpaceIDs: [shownSpace]))
        XCTAssertEqual(kept.delay, 30 * 60, "A choice the person stored stands when the default moves.")
        XCTAssertNil(BrowserTabSleepSchedule(stored: SleepingTabsPreference.never, shownSpaceIDs: [shownSpace]))
    }

    func testTheFiveHiddenTabsShownMostRecentlyNeverSleepOnTheTimer() throws {
        XCTAssertEqual(BrowserTabSleepSchedule.protectedRecentCount, 5)
        let schedule = try XCTUnwrap(BrowserTabSleepSchedule(stored: 15, shownSpaceIDs: [shownSpace]))
        // Seven tabs shown a minute apart; the last is still on screen.
        let tabs = (0..<7).map { index in
            Tab(
                id: UUID(), spaceID: shownSpace, lastShown: start.addingTimeInterval(Double(index) * 60),
                holds: index == 6 ? .shown : [])
        }
        let nextDay = start.addingTimeInterval(24 * 3_600)

        XCTAssertEqual(
            schedule.tabsToSleep(among: tabs, at: nextDay), [tabs[0].id],
            "Only the hidden tab shown least recently sleeps; the five after it stay, and the shown tab takes no slot.")
        XCTAssertEqual(
            schedule.tabsToSleep(among: Array(tabs[1...]), at: nextDay), [],
            "Five hidden tabs are all protected however long ago they were shown.")
    }

    func testATabInASpaceNoWindowShowsSleepsAfterHalfTheDelay() throws {
        let schedule = try XCTUnwrap(
            BrowserTabSleepSchedule(stored: 15, shownSpaceIDs: [shownSpace], protectedRecentCount: 0))
        let parked = Tab(id: UUID(), spaceID: parkedSpace, lastShown: start)
        let hidden = Tab(id: UUID(), spaceID: shownSpace, lastShown: start)
        XCTAssertEqual(schedule.delay(for: parked), 7.5 * 60)
        XCTAssertEqual(schedule.delay(for: hidden), 15 * 60)

        XCTAssertEqual(schedule.tabsToSleep(among: [parked, hidden], at: start.addingTimeInterval(7.5 * 60 - 1)), [])
        XCTAssertEqual(
            schedule.tabsToSleep(among: [parked, hidden], at: start.addingTimeInterval(7.5 * 60)), [parked.id])
        XCTAssertEqual(
            schedule.tabsToSleep(among: [parked, hidden], at: start.addingTimeInterval(15 * 60 - 1)), [parked.id])
        XCTAssertEqual(
            Set(schedule.tabsToSleep(among: [parked, hidden], at: start.addingTimeInterval(15 * 60))),
            [parked.id, hidden.id])
    }

    func testAHeldTabNeverSleepsOnTheTimer() throws {
        let schedule = try XCTUnwrap(BrowserTabSleepSchedule(stored: 5, shownSpaceIDs: [], protectedRecentCount: 0))
        let holds: [BrowserTabSleepSchedule.Hold] = [
            .shown, .keptLoaded, .agentHeld, .typedText, .playing, .capturing, .pictureInPicture, .transient,
        ]
        let nextWeek = start.addingTimeInterval(7 * 24 * 3_600)
        for hold in holds {
            let held = Tab(id: UUID(), spaceID: parkedSpace, lastShown: start, holds: hold)
            XCTAssertEqual(schedule.tabsToSleep(among: [held], at: nextWeek), [], "\(hold) keeps the page loaded.")
        }
        let free = Tab(id: UUID(), spaceID: parkedSpace, lastShown: start)
        XCTAssertEqual(schedule.tabsToSleep(among: [free], at: nextWeek), [free.id])
    }

    func testEfficiencyModeCapsDelaysTightensProtectedBudgetAndSteepensHiddenSpaceShare() throws {
        let capped = try XCTUnwrap(
            BrowserTabSleepSchedule(
                stored: 15, shownSpaceIDs: [shownSpace], protectedRecentCount: 0, efficiencyMode: true))
        XCTAssertEqual(capped.delay, 5 * 60)
        XCTAssertEqual(capped.hiddenSpaceDelayShare, BrowserTabSleepSchedule.efficiencyHiddenSpaceDelayShare)

        let parked = Tab(id: UUID(), spaceID: parkedSpace, lastShown: start)
        let hidden = Tab(id: UUID(), spaceID: shownSpace, lastShown: start)
        XCTAssertEqual(capped.delay(for: parked), 1.25 * 60)
        XCTAssertEqual(capped.delay(for: hidden), 5 * 60)
        XCTAssertEqual(
            capped.tabsToSleep(among: [parked, hidden], at: start.addingTimeInterval(1.25 * 60)),
            [parked.id])
        XCTAssertEqual(
            Set(capped.tabsToSleep(among: [parked, hidden], at: start.addingTimeInterval(5 * 60))),
            [parked.id, hidden.id])

        // Default protected recent budget tightens to 1 in Efficiency Mode while
        // preserving explicit holds.
        let defaultEfficiency = try XCTUnwrap(
            BrowserTabSleepSchedule(stored: 15, shownSpaceIDs: [shownSpace], efficiencyMode: true))
        XCTAssertEqual(
            defaultEfficiency.protectedRecentCount,
            BrowserTabSleepSchedule.efficiencyProtectedRecentCount)
        let recentTabs: [Tab] = (0..<5).map { index in
            let holds: BrowserTabSleepSchedule.Hold =
                if index == 4 {
                    .shown
                } else if index == 0 {
                    .typedText
                } else {
                    []
                }
            return Tab(
                id: UUID(), spaceID: shownSpace, lastShown: start.addingTimeInterval(Double(index) * 60),
                holds: holds)
        }
        let later = start.addingTimeInterval(3_600)
        XCTAssertEqual(
            Set(defaultEfficiency.tabsToSleep(among: recentTabs, at: later)),
            Set([recentTabs[1].id, recentTabs[2].id]),
            "Efficiency Mode keeps only the single most recent hidden tab plus held tabs awake.")

        XCTAssertNil(
            BrowserTabSleepSchedule(
                stored: SleepingTabsPreference.never, shownSpaceIDs: [shownSpace], efficiencyMode: true))
    }

    func testMemoryPressureEvictsOldestUnheldHiddenTabsEvenInsideProtectedRecentWindow() {
        let tabs = [
            Tab(id: UUID(), spaceID: shownSpace, lastShown: start.addingTimeInterval(10)),
            Tab(id: UUID(), spaceID: shownSpace, lastShown: start.addingTimeInterval(20), holds: .typedText),
            Tab(id: UUID(), spaceID: shownSpace, lastShown: start.addingTimeInterval(30)),
            Tab(id: UUID(), spaceID: shownSpace, lastShown: start.addingTimeInterval(40), holds: .playing),
            Tab(id: UUID(), spaceID: shownSpace, lastShown: start.addingTimeInterval(50)),
            Tab(id: UUID(), spaceID: shownSpace, lastShown: start.addingTimeInterval(60), holds: .agentHeld),
            Tab(id: UUID(), spaceID: shownSpace, lastShown: start.addingTimeInterval(70), holds: .shown),
        ]

        // Warning evicts half (rounded up, oldest-shown first) of the 3 unheld
        // hidden tabs even though all 6 hidden tabs sit inside the 5-tab window.
        XCTAssertEqual(
            BrowserTabSleepSchedule.tabsToEvictForMemoryPressure(.warning, among: tabs),
            [tabs[0].id, tabs[2].id])
        // Warning in Efficiency Mode or critical pressure evicts every unheld
        // hidden tab oldest-first while preserving every Hold.
        XCTAssertEqual(
            BrowserTabSleepSchedule.tabsToEvictForMemoryPressure(.warning, among: tabs, efficiencyMode: true),
            [tabs[0].id, tabs[2].id, tabs[4].id])
        XCTAssertEqual(
            BrowserTabSleepSchedule.tabsToEvictForMemoryPressure(.critical, among: tabs),
            [tabs[0].id, tabs[2].id, tabs[4].id])
    }
}
