import Foundation

extension BrowserMacAgents {
    // MARK: - Types

    private struct CapabilityQuery: Decodable {
        let tab: UUID?
    }

    // MARK: - Actions - Discovery

    /// Does not claim, load, observe or render any page. A requested tab must
    /// already be visible through this session's current core reach.
    func sessionCapabilities(_ call: BrowserAgentCall) async throws(BrowserAgentFailure) -> AgentToolResult {
        let query = try call.arguments(CapabilityQuery.self)
        let reach = try reach(call)
        var residentSupportsBoundary: Bool?
        if let tabID = query.tab {
            guard reach.spaces.contains(where: { $0.tabs.contains { $0.tabID == tabID } }) else {
                throw .rejected(.agentTabUnavailable(AgentTabUnavailable(tabID: tabID)))
            }
            residentSupportsBoundary = application.pages.residentPage(ofTab: tabID).map(Self.hasAgentNavigationBoundary)
        }
        let engines = core.state.engines?.engines.map(\.kind) ?? []
        let boundary = Self.supportsAgentPage(residentSupportsBoundary: residentSupportsBoundary, engines: engines)
        let rosterBoundary = Self.supportsAgentPage(residentSupportsBoundary: nil, engines: engines)
        let tools = BrowserAgentTool.all.map { tool in
            let failure = tool.refusal(
                pageBoundary: tool.definition.targetsExistingTab ? boundary : rosterBoundary,
                scriptsAllowed: core.state.agentPreferences.runsScripts)
            return AgentToolAvailability(
                name: tool.definition.name, eligible: failure == nil, refusal: failure?.refusal)
        }
        return .data(
            AgentSessionCapabilities(
                session: call.sessionID, tab: query.tab, allowedSpaces: reach.spaces.count,
                lockedSpaces: reach.spaces.filter(\.isLocked).count, tools: tools,
                eligibilityScope: .engineAndScriptPolicy,
                cancellation: .cooperativeNoRollback, submittedEffectsMayContinue: true,
                authorizationRecheckedOnEveryCall: true),
            note: "Eligibility covers current engine/script policy, not authorization or tested website success. "
                + "Origin, document type, tab placement, page readiness and input targets still need per-call validation. "
                + "Eligibility may change after navigation, engine changes, locking or revocation. "
                + "Cancellation cannot undo or stop already submitted engine effects.")
    }
}
