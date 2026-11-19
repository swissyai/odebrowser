import AppKit
import XCTest

@testable import Ode

/// The welcome walkthrough's order, Skip and restart; the key mirror and its
/// hint; and the controller hearing only the real outcomes of each step.
@MainActor
final class BrowserWalkthroughTests: XCTestCase {
    // MARK: - Step state

    func testStepsRunInOrderAndOnlyTheirOwnOutcomeMovesThemOn() {
        var state = BrowserWalkthroughState()
        XCTAssertFalse(state.isRunning)
        state.start()
        XCTAssertEqual(state.step, .pressCommandT)
        XCTAssertEqual(state.done, 0)
        // Another step's outcome, early, changes nothing.
        XCTAssertFalse(state.receive(.tabSaved))
        XCTAssertFalse(state.receive(.wentSomewhereFromCommandBar))
        XCTAssertEqual(state.step, .pressCommandT)
        XCTAssertTrue(state.receive(.commandBarOpenedByChord))
        XCTAssertEqual(state.step, .goSomewhere)
        XCTAssertTrue(state.receive(.wentSomewhereFromCommandBar))
        XCTAssertEqual(state.step, .saveTab)
        XCTAssertFalse(state.receive(.siteSearchEntered))
        XCTAssertTrue(state.receive(.tabSaved))
        XCTAssertEqual(state.step, .searchSite)
        XCTAssertEqual(state.progressDescription, "3 of 10 done")
        XCTAssertTrue(state.receive(.siteSearchEntered))
        XCTAssertNil(state.step)
        XCTAssertEqual(state.done, 4)
        XCTAssertEqual(state.ending, .finished)
    }

    func testSkipEndsAtOnceFromAnyStepAndStartBeginsAgainFromStepOne() {
        for steps in 0..<4 {
            var state = BrowserWalkthroughState()
            state.start()
            for step in BrowserWalkthroughStep.allCases.prefix(steps) { state.receive(step.completion) }
            state.skip()
            XCTAssertFalse(state.isRunning)
            XCTAssertEqual(state.ending, .skipped)
            XCTAssertEqual(state.done, steps)
            state.start()
            XCTAssertEqual(state.step, .pressCommandT)
            XCTAssertEqual(state.done, 0)
            XCTAssertNil(state.ending)
        }
    }

    func testAStepThatCannotApplyIsPassedOverAndNotCountedAsDone() {
        var state = BrowserWalkthroughState()
        state.start()
        state.receive(.commandBarOpenedByChord)
        state.receive(.wentSomewhereFromCommandBar, applies: { $0 != .saveTab })
        XCTAssertEqual(state.step, .searchSite)
        XCTAssertEqual(state.passedOver, [.saveTab])
        XCTAssertEqual(state.done, 2)
    }

    func testEachStepShowsTheSpecifiedWordsAndKeys() {
        XCTAssertEqual(BrowserWalkthroughStep.pressCommandT.heading, "Press ⌘T")
        XCTAssertEqual(BrowserWalkthroughStep.pressCommandT.line, "Everything in Ode starts here.")
        XCTAssertEqual(BrowserWalkthroughStep.pressCommandT.keys, [.command, .character("t")])
        XCTAssertEqual(BrowserWalkthroughStep.goSomewhere.heading, "Type where you want to go. Press Enter.")
        XCTAssertNil(BrowserWalkthroughStep.goSomewhere.line)
        XCTAssertEqual(BrowserWalkthroughStep.goSomewhere.keys, [.enter])
        XCTAssertEqual(BrowserWalkthroughStep.saveTab.line, "Drag it above the line. Saved tabs stay put.")
        XCTAssertEqual(BrowserWalkthroughStep.saveTab.keys, [])
        XCTAssertEqual(BrowserWalkthroughStep.searchSite.line, "Type the site, then press Tab.")
        XCTAssertEqual(BrowserWalkthroughStep.searchSite.keys, [.tab])
        XCTAssertEqual(BrowserWalkthroughKey.enter.legend, "enter")
        XCTAssertEqual(BrowserWalkthroughKey.character("t").legend, "T")
        XCTAssertEqual(BrowserWalkthroughKey.command.name, "Command")
        XCTAssertTrue(BrowserWalkthroughKey.command.isModifier)
        XCTAssertFalse(BrowserWalkthroughKey.tab.isModifier)
    }

    // MARK: - Key mirror

    func testTheMirrorFollowsRealKeysAndAReleasedModifierLetsGoOfItsChord() {
        let mirror = BrowserWalkthroughKeyMirror()
        mirror.modifiersChanged(command: true, option: false)
        XCTAssertTrue(mirror.isDown(.command))
        mirror.keyDown(.character("t"))
        XCTAssertTrue(mirror.isDown(.character("t")))
        mirror.keyUp(.character("t"))
        XCTAssertFalse(mirror.isDown(.character("t")))
        XCTAssertTrue(mirror.isDown(.command))
        // A key-up the system never sends while Command is held: letting go of
        // Command releases it too.
        mirror.keyDown(.character("t"))
        mirror.modifiersChanged(command: false, option: false)
        XCTAssertFalse(mirror.isDown(.command))
        XCTAssertFalse(mirror.isDown(.character("t")))
        XCTAssertEqual(mirror.changes.map(\.isDown), [true, true, false, true, false, false])
    }

    func testTheHintPlaysTheChordAtItsSetTimes() {
        let script = BrowserWalkthroughKeyMirror.hintScript(for: [.command, .character("t")])
        XCTAssertEqual(script.map(\.key), [.command, .character("t"), .character("t"), .command])
        XCTAssertEqual(script.map(\.isDown), [true, true, false, false])
        XCTAssertEqual(script.map { Int(($0.at * 1000).rounded()) }, [0, 120, 320, 400])
        XCTAssertEqual(BrowserWalkthroughKeyMirror.hintScript(for: [.enter]).map(\.isDown), [true, false])
        XCTAssertEqual(BrowserWalkthroughKeyMirror.hintDelay, 10)
    }

    func testAHintDrawsThePressButIsNeverThePersonsKeys() async throws {
        let mirror = BrowserWalkthroughKeyMirror()
        mirror.playHint([.command, .character("t")])
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(mirror.isDown(.command))
        XCTAssertTrue(mirror.held.isEmpty)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertFalse(mirror.isDown(.command))
        XCTAssertFalse(mirror.isDown(.character("t")))
    }

    // MARK: - Controller

    func testOnlyTheRealChordCompletesStepOne() throws {
        let fixture = makeWalkthrough()
        let walkthrough = fixture.walkthrough
        walkthrough.restart()
        // Opened by a click or a menu: no keys down.
        walkthrough.commandBarOpened()
        XCTAssertEqual(walkthrough.step, .pressCommandT)
        // A hint draws Command and T but is not the person's chord.
        walkthrough.mirror.playHint([.command, .character("t")])
        walkthrough.commandBarOpened()
        XCTAssertEqual(walkthrough.step, .pressCommandT)
        walkthrough.mirror.cancelHint()
        walkthrough.mirror.modifiersChanged(command: true, option: false)
        walkthrough.mirror.keyDown(.character("t"))
        walkthrough.commandBarOpened()
        XCTAssertEqual(walkthrough.step, .goSomewhere)
        XCTAssertTrue(walkthrough.isAnswering)
        XCTAssertTrue(walkthrough.showsSurface)
    }

    func testTheChordCompletesStepOneWhetherItOpensTheBarOrFocusesTheStartPagesField() {
        for startPageFits in [false, true] {
            let fixture = makeWalkthrough()
            let walkthrough = fixture.walkthrough
            fixture.chrome.startPageCommandBarFits(startPageFits)
            walkthrough.restart()
            walkthrough.mirror.modifiersChanged(command: true, option: false)
            walkthrough.mirror.keyDown(.character("t"))
            fixture.chrome.openNewTab(isStartPageSelected: true)
            XCTAssertEqual(walkthrough.step, .goSomewhere, "Start Page fits the Command Bar: \(startPageFits)")
        }
    }

    func testStepsTwoToFourCompleteOnTheirOutcomesAndTheEndOpensGettingStarted() throws {
        let fixture = makeWalkthrough()
        let walkthrough = fixture.walkthrough
        let browser = fixture.browser
        walkthrough.restart()
        walkthrough.mirror.modifiersChanged(command: true, option: false)
        walkthrough.mirror.keyDown(.character("t"))
        walkthrough.commandBarOpened()
        walkthrough.wentSomewhereFromCommandBar()
        XCTAssertEqual(walkthrough.step, .saveTab)
        let space = try XCTUnwrap(browser.shownSpace)
        let tab = try XCTUnwrap(space.tabs.models.first { $0.placement == .current })
        XCTAssertTrue(browser.moveSessionTab(tab.id, in: space.id, to: .saved))
        walkthrough.sessionChanged()
        XCTAssertEqual(walkthrough.step, .searchSite)
        // Another move does not count.
        walkthrough.moveMade(.splitView)
        XCTAssertEqual(walkthrough.step, .searchSite)
        walkthrough.moveMade(.siteSearch)
        XCTAssertFalse(walkthrough.isRunning)
        XCTAssertEqual(walkthrough.disposition, .finished)
        XCTAssertEqual(browser.shownTab?.nativeTabContent, .gettingStarted)
    }

    func testASiteSearchCountsOnlyWhenItIsMadeInThisWindow() {
        let fixture = makeWalkthrough()
        let walkthrough = fixture.walkthrough
        // A window that is not key, as another window's search finds it.
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered,
            defer: true)
        window.isReleasedWhenClosed = false
        walkthrough.attach(to: window)
        walkthrough.restart()
        walkthrough.mirror.modifiersChanged(command: true, option: false)
        walkthrough.mirror.keyDown(.character("t"))
        walkthrough.commandBarOpened()
        walkthrough.wentSomewhereFromCommandBar()
        walkthrough.mirror.releaseAll()
        let space = fixture.browser.shownSpace
        if let space, let tab = space.tabs.models.first(where: { $0.placement == .current }) {
            _ = fixture.browser.moveSessionTab(tab.id, in: space.id, to: .saved)
        }
        walkthrough.sessionChanged()
        XCTAssertEqual(walkthrough.step, .searchSite)
        fixture.chrome.dismissCommandPalette()
        walkthrough.moveMade(.siteSearch)
        XCTAssertEqual(walkthrough.step, .searchSite, "Made with this window's Command Bar closed")
        fixture.chrome.presentCommandPalette()
        walkthrough.moveMade(.siteSearch)
        XCTAssertFalse(walkthrough.isRunning)
        XCTAssertEqual(walkthrough.disposition, .finished)
        walkthrough.skip()
        window.close()
    }

    func testSkipEndsWithoutOpeningAnythingAndARestartBeginsAtStepOne() {
        let fixture = makeWalkthrough()
        let walkthrough = fixture.walkthrough
        let shown = fixture.browser.shownTab?.id
        walkthrough.restart()
        walkthrough.skip()
        XCTAssertFalse(walkthrough.isRunning)
        XCTAssertEqual(walkthrough.disposition, .skipped)
        XCTAssertEqual(fixture.browser.shownTab?.id, shown)
        walkthrough.restart()
        XCTAssertEqual(walkthrough.step, .pressCommandT)
        XCTAssertEqual(walkthrough.state.done, 0)
    }

    func testTheFirstRunStartsItOnlyOnceButARestartAlwaysDoes() {
        let suite = "BrowserWalkthroughTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)
        defer { defaults?.removePersistentDomain(forName: suite) }
        let fixture = makeWalkthrough(defaults: defaults)
        fixture.walkthrough.start(after: nil, automatically: true)
        XCTAssertTrue(fixture.walkthrough.isRunning)
        fixture.walkthrough.skip()
        let again = BrowserWalkthrough(defaults: defaults, browser: fixture.browser, chrome: fixture.chrome)
        again.start(after: nil, automatically: true)
        XCTAssertFalse(again.isRunning)
        again.restart()
        XCTAssertTrue(again.isRunning)
    }

    func testThePrivateWindowNeverRunsIt() {
        let browser = BrowserStore.privateBrowsing()
        let chrome = BrowserChromeState()
        let walkthrough = BrowserWalkthrough(defaults: nil, browser: browser, chrome: chrome)
        walkthrough.restart()
        XCTAssertFalse(walkthrough.isRunning)
    }

    func testWalkthroughDisplayFontResolvesBricolageGrotesqueWithRequestedAxes() throws {
        let font = try XCTUnwrap(OdeTypography.walkthroughDisplayCTFont(46, weight: 720))
        XCTAssertEqual(CTFontCopyFamilyName(font) as String, "Bricolage Grotesque 96pt ExtraBold")
        let variation = try XCTUnwrap(CTFontCopyVariation(font) as? [NSNumber: Double])
        XCTAssertEqual(variation[NSNumber(value: 0x7767_6874)], 720)
        XCTAssertEqual(variation[NSNumber(value: 0x6F70_737A)], 46)
    }

    func testFloatingSurfaceReliefIsDistinctFromRaised() {
        XCTAssertNotEqual(OdeSoftRelief.floating, .raised)
        XCTAssertNotEqual(OdeSoftPalette.light.floatingShadow, OdeSoftPalette.dark.floatingShadow)
    }

    // MARK: - Fixtures

    private struct Fixture {
        let browser: BrowserStore
        let chrome: BrowserChromeState
        let walkthrough: BrowserWalkthrough
    }

    private func makeWalkthrough(defaults: UserDefaults? = nil) -> Fixture {
        let browser = BrowserStore(seed: .preview)
        let chrome = BrowserChromeState()
        let walkthrough = BrowserWalkthrough(defaults: defaults, browser: browser, chrome: chrome)
        chrome.walkthrough = walkthrough
        return Fixture(browser: browser, chrome: chrome, walkthrough: walkthrough)
    }
}
