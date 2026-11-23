import WebKit
import XCTest

@testable import Ode

@MainActor
final class BrowserPageEngineMoveTests: XCTestCase {
    /// A page the core moves to another engine closes on the engine it left
    /// and stays the core's, and the page hosting it takes the new engine's
    /// view in place: its tab keeps the same page, and the new engine's first
    /// load reaches the new view. WebKit stands in for the engine the page
    /// moves to, which builds the page anew as any other engine would.
    func testAMovedPageKeepsItsIdentityAndHostsTheNewEnginesView() async throws {
        let tab = TabState.Seed(title: "Moving", url: nil, placement: .current)
        let space = SpaceState.Seed(
            id: UUID(), profileID: UUID(), name: "Moves", symbol: "arrow.left.arrow.right",
            accent: .teal, folders: [], tabs: [tab])
        let browser = BrowserStore.hostingPages(
            SessionState.Seed(spaces: [space]), showing: space.id, tabs: [space.id: tab.id])
        let pool = BrowserPagePool(browser: browser, usesEphemeralWebsiteDataStores: true)
        pool.present(tab: tab.id, in: space.id)
        let page = try XCTUnwrap(pool.activePage)
        let corePage = page.corePage
        let engines = browser.core.engines
        let leftView = try XCTUnwrap(page.webKitView)

        // The core closes the page on the engine it leaves.
        engines.run(.closePage(ClosePage(pageID: corePage.id, keepsState: false)), on: .webKit)
        XCTAssertTrue(engines.page(corePage.id) === corePage, "A page moving on is still the core's page.")

        // It creates the page on the engine it moves to, which hands the page
        // what it built before the core loads it.
        engines.run(
            .createPage(
                CreatePage(
                    pageID: corePage.id, profileID: space.profileID, isPrivate: false, windowID: browser.windowID,
                    restoreState: nil)),
            on: .webKit)
        let movedView = try XCTUnwrap(page.webKitView)
        XCTAssertFalse(movedView === leftView)
        XCTAssertNil(leftView.navigationDelegate, "The engine the page left no longer hosts it.")
        XCTAssertTrue(pool.activePage === page)
        XCTAssertTrue(pool.presentedPage(for: tab.id) === page)
        XCTAssertTrue(page.nativeView === movedView)

        engines.run(.loadPage(LoadPage(pageID: corePage.id, url: "about:blank", entryID: nil)), on: .webKit)
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while movedView.url == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(movedView.url?.absoluteString, "about:blank")
        XCTAssertNil(leftView.url)
    }

    func testWebKitSpaceRoutesToWebKitWithoutStartingChromiumEvenWhenDeviceDefaultIsChromium() throws {
        let webKitTab = TabState.Seed(
            title: "WebKit Tab", url: URL(string: "https://example.com/")!, placement: .current)
        let webKitSpace = SpaceState.Seed(
            id: UUID(), profileID: UUID(), name: "WebKit Space", symbol: "safari",
            accent: .teal, folders: [], tabs: [webKitTab])
        let defaultTab = TabState.Seed(
            title: "Default Tab", url: URL(string: "https://example.org/")!, placement: .current)
        let defaultSpace = SpaceState.Seed(
            id: UUID(), profileID: UUID(), name: "Default Space", symbol: "globe",
            accent: .teal, folders: [], tabs: [defaultTab])

        let core = OdeCore()
        let recordingChromium = RecordingChromiumBinding()
        core.engines.register(recordingChromium, isDefault: true)
        core.engines.register(WebKitEngineBinding(keepsProfilesInMemory: true), isDefault: false)

        let browser = BrowserStore(
            seed: SessionState.Seed(spaces: [webKitSpace, defaultSpace]),
            showing: webKitSpace.id,
            tabs: [webKitSpace.id: webKitTab.id, defaultSpace.id: defaultTab.id],
            core: core)
        let pool = BrowserPagePool(browser: browser, usesEphemeralWebsiteDataStores: true)

        try core.send(SelectSpaceEngine(spaceID: webKitSpace.id, engine: .webKit))
        XCTAssertEqual(core.state.effectiveDefaultEngine(forSpace: webKitSpace.id), .webKit)
        XCTAssertFalse(core.state.defaultEngineSupports(.extensions, inSpace: webKitSpace.id))
        XCTAssertEqual(core.state.effectiveDefaultEngine(forSpace: defaultSpace.id), .chromium)
        XCTAssertTrue(core.state.defaultEngineSupports(.extensions, inSpace: defaultSpace.id))
        XCTAssertTrue(recordingChromium.commands.isEmpty)

        // Opening a tab in the WebKit Space hosts it on WebKit and never touches Chromium.
        pool.present(tab: webKitTab.id, in: webKitSpace.id)
        let webKitPage = try XCTUnwrap(pool.presentedPage(for: webKitTab.id))
        XCTAssertNotNil(webKitPage.webKitView)
        XCTAssertEqual(webKitPage.corePage.state?.engine, .webKit)
        XCTAssertTrue(recordingChromium.commands.isEmpty)

        // A Space without an override continues to route to Chromium (device/product default).
        pool.present(tab: defaultTab.id, in: defaultSpace.id)
        XCTAssertTrue(
            recordingChromium.commands.contains {
                if case .createPage = $0 { return true }
                return false
            })

        // Clearing the Space override returns it to the device default.
        try core.send(SelectSpaceEngine(spaceID: webKitSpace.id, engine: nil))
        XCTAssertEqual(core.state.effectiveDefaultEngine(forSpace: webKitSpace.id), .chromium)
        XCTAssertTrue(core.state.defaultEngineSupports(.extensions, inSpace: webKitSpace.id))
    }
}

@MainActor
private final class RecordingChromiumBinding: EngineBinding {
    let integration = BrowserEngineRegistration.chromium
    private(set) var commands: [EngineCommand] = []
    private weak var engines: Engines?

    func attach(to engines: Engines) {
        self.engines = engines
    }

    func host(_ page: CorePage) -> any EngineHostedPage {
        StubHostedPage()
    }

    func run(_ command: EngineCommand) {
        commands.append(command)
    }

    func icon(of pageID: UUID) -> Data? { nil }
}

@MainActor
private final class StubHostedPage: EngineHostedPage {}
