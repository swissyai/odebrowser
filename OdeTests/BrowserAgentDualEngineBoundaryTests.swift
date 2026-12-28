import AppKit
import XCTest

@testable import Ode

/// Verifies that agent page eligibility admits both WebKit and Chromium rosters
/// once both enforce pre-request navigation approval, while still refusing an
/// empty roster or an unsupported resident adapter, and that popup inheritance
/// preserves the opener tab's origin gate across navigations and redirects.
@MainActor
final class BrowserAgentDualEngineBoundaryTests: XCTestCase {
    // MARK: - Actions - Boundary

    func testSupportsAgentPageAdmitsWebKitAndChromiumRostersOnly() {
        XCTAssertTrue(BrowserMacAgents.supportsAgentPage(residentSupportsBoundary: nil, engines: [.webKit]))
        XCTAssertTrue(BrowserMacAgents.supportsAgentPage(residentSupportsBoundary: nil, engines: [.chromium]))
        XCTAssertTrue(
            BrowserMacAgents.supportsAgentPage(residentSupportsBoundary: nil, engines: [.webKit, .chromium]))
        XCTAssertTrue(
            BrowserMacAgents.supportsAgentPage(residentSupportsBoundary: true, engines: [.chromium, .webKit]))

        XCTAssertFalse(BrowserMacAgents.supportsAgentPage(residentSupportsBoundary: nil, engines: []))
        XCTAssertFalse(
            BrowserMacAgents.supportsAgentPage(residentSupportsBoundary: false, engines: [.webKit, .chromium]))
        XCTAssertFalse(BrowserMacAgents.supportsAgentPage(residentSupportsBoundary: false, engines: [.chromium]))
    }

    func testDualEngineRosterAdmitsSessionCapabilitiesAndClaims() async throws {
        let application = try BrowserMacApplication()
        let host = WebKitShellHost()
        let windows = BrowserMacWindows(application: application, engineHost: host)
        let agents = BrowserMacAgents(application: application, windows: windows)
        let core = application.browser.core
        let space = try XCTUnwrap(application.browser.shownSpace)
        let originalRoster = try XCTUnwrap(core.state.engines)
        let blank = try XCTUnwrap(URL(string: "about:blank"))
        defer {
            EnginesChanged(roster: originalRoster).apply(to: core.state)
            application.pages.reconcile(validTabIDs: [])
            withExtendedLifetime(host) {}
        }
        let identity = AgentIdentity(teamID: nil, signingID: nil, path: "/fixture/agent", client: nil)
        let session = UUID()
        try core.send(SetAgents(isOn: true))
        try core.send(AllowAgentSpace(spaceID: space.id, allowed: true))
        try core.send(ApproveAgent(agent: ApprovedAgent(identity: identity, name: "Fixture")))
        try core.send(BeginAgentSession(sessionID: session, identity: identity, name: "Fixture"))
        let fixture = try AgentLinkFixture(sessionID: session)
        defer { fixture.close() }

        for kinds: [EngineKind] in [[.chromium], [.webKit, .chromium]] {
            EnginesChanged(
                roster: EngineRoster(
                    engines: kinds.map { EngineState(kind: $0, capabilities: [], isDefault: $0 == kinds.first) },
                    offered: [], badged: [])
            ).apply(to: core.state)
            let tabID = try XCTUnwrap(application.browser.openNewTab(url: blank, in: space.id, selecting: false))
            let call = BrowserAgentCall(
                agents: agents, link: fixture.link, sessionID: session,
                arguments: .object(["tab": .string(tabID.uuidString)]))

            let discovery = try await BrowserAgentTool.sessionCapabilities.perform(call)
            let capabilities = try XCTUnwrap(discovery.structuredContent.data).decoded(
                as: AgentSessionCapabilities.self)
            XCTAssertEqual(
                capabilities.tools.first { $0.name == AgentToolDefinition.openTab.name }?.eligible, true)
            XCTAssertEqual(
                capabilities.tools.first { $0.name == AgentToolDefinition.takeSnapshot.name }?.eligible, true)
            let screenshot = try XCTUnwrap(
                capabilities.tools.first { $0.name == AgentToolDefinition.screenshot.name })
            XCTAssertFalse(screenshot.eligible)
            XCTAssertEqual(screenshot.refusal, .screenshotRedactionUnavailable)

            let (_, claimed) = try agents.claim(tabID, call)
            XCTAssertEqual(claimed.id, tabID)
            XCTAssertTrue(fixture.link.drivenTabs.contains(tabID))
            BrowserAgentOriginGate.sessions.release(tabID, by: fixture.link.gate)
            fixture.link.drivenTabs.remove(tabID)
        }
    }

    func testInheritedPopupRetainsOpenerTabGateForRedirectsAndBlankWindows() throws {
        let openerTabID = UUID()
        let popupPageID = UUID()
        let startURL = try XCTUnwrap(URL(string: "https://origin.example/start"))
        let sameOriginURL = try XCTUnwrap(URL(string: "https://origin.example/popup"))
        let otherOriginURL = try XCTUnwrap(URL(string: "https://other.example/escaped"))

        let gate = BrowserAgentOriginGate()
        gate.enter(UUID(), as: nil)
        BrowserAgentOriginGate.sessions.drive(openerTabID, by: gate)
        defer { BrowserAgentOriginGate.sessions.release(openerTabID, by: gate) }

        XCTAssertFalse(BrowserAgentOriginGate.sessions.admitsWindow(at: nil, inTab: openerTabID, from: startURL))
        XCTAssertEqual(gate.takeHeld(openerTabID), BrowserAgentOriginGate.blankWindow)

        XCTAssertTrue(
            BrowserAgentOriginGate.sessions.admitsWindow(at: sameOriginURL, inTab: openerTabID, from: startURL))
        BrowserAgentOriginGate.sessions.inherit(pageID: popupPageID, fromTab: openerTabID, current: startURL)

        let source = try XCTUnwrap(
            BrowserAgentOriginGate.sessions.source(forPage: popupPageID, inTab: nil, current: nil))
        XCTAssertEqual(source.tabID, openerTabID)
        XCTAssertEqual(source.current, startURL)
        XCTAssertFalse(
            BrowserAgentOriginGate.sessions.admits(
                navigationTo: otherOriginURL, inTab: source.tabID, from: source.current))
        XCTAssertEqual(gate.request(for: openerTabID)?.origin, "https://other.example")
        XCTAssertEqual(gate.takeHeld(openerTabID), "https://other.example")
    }
}
