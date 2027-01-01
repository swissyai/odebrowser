import Foundation

extension BrowserMacAgents {
    // MARK: - Types

    private struct SearchQuery: Decodable {
        let space: UUID?
    }

    private struct SearchCatalog: Encodable {
        struct Provider: Encodable {
            let id: String
            let name: String
            let shortcuts: [String]
            let url: String
        }
        let providers: [Provider]
        let defaultProvider: Provider?
    }

    private struct HistoryQuery: Decodable {
        let query: String?
        let limit: Int?
        let domain: String?
    }

    private struct HistoryDeletion: Decodable {
        let space: UUID
        let url: String
    }

    private struct HistoryDeletionReceipt: Encodable {
        let space: UUID
        let removed: Int
    }

    private struct HistoryList: Encodable {
        struct Entry: Encodable {
            let id: UUID
            let space: UUID
            let spaceName: String
            let url: String
            let title: String
            let lastVisitedAt: String
            let lastVisitTime: Double
        }
        let entries: [Entry]
    }

    // MARK: - Actions - Search

    func listSearchProviders(_ call: BrowserAgentCall) throws(BrowserAgentFailure) -> AgentToolResult {
        let query = try call.arguments(SearchQuery.self)
        let space = try resolveSpace(query.space, call)
        let catalog = BrowserSearchCatalog(core: core)
        func describe(_ provider: SearchProvider) -> SearchCatalog.Provider {
            .init(id: provider.name, name: provider.title, shortcuts: provider.shortcuts, url: provider.searchTemplate)
        }
        let searched = try reach(call).workspaceID.flatMap { catalog.search(of: space.id, in: $0) }
        return .data(
            SearchCatalog(
                providers: catalog.providers.filter { catalog.isEnabled($0) }.map(describe),
                defaultProvider: searched.map { describe($0.provider) }))
    }

    // MARK: - Actions - History

    /// Minimum cosine similarity for semantic fallback matches in `search_history`.
    static let semanticHistoryScoreThreshold: Float = 0.38

    /// Reads live core history, filtering before the global cap; combines exact
    /// lexical matches with on-device semantic recall for conceptual queries.
    func searchHistory(_ call: BrowserAgentCall) async throws(BrowserAgentFailure) -> AgentToolResult {
        let query = try call.arguments(HistoryQuery.self)
        let limit = query.limit ?? 25
        guard (1...1000).contains(limit) else { throw .invalidArguments("limit must be between 1 and 1000.") }
        let reach = try reach(call)
        guard let workspaceID = reach.workspaceID, let workspace = core.state.workspaces[workspaceID] else {
            throw .rejected(.agentsOff(AgentsOff()))
        }
        let rawQuery = (query.query ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let terms = rawQuery.lowercased().split(whereSeparator: { $0.isWhitespace })
        let domain = query.domain?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let eligible = eligibleHistoryEntries(in: workspace, reach: reach, domain: domain)
        let ranked = await rankHistoryEntries(eligible, rawQuery: rawQuery, terms: terms, limit: limit)
        return .data(HistoryList(entries: ranked))
    }

    private func eligibleHistoryEntries(
        in workspace: WorkspaceModel,
        reach: AgentReachList,
        domain: String?
    ) -> [(entry: HistoryList.Entry, searchableText: String)] {
        reach.spaces.filter { !$0.isLocked }.flatMap { reached -> [(HistoryList.Entry, String)] in
            guard let space = workspace.spaces.model(reached.spaceID) else { return [] }
            return space.history.entries.compactMap { entry in
                // Browser and extension pages are outside the agent's reach, even if persisted as history.
                guard let url = URL(string: entry.url), let scheme = url.scheme?.lowercased(),
                    scheme == "http" || scheme == "https", let host = url.host?.lowercased()
                else { return nil }
                if let domain, !domain.isEmpty {
                    guard host == domain || host.hasSuffix("." + domain) else { return nil }
                }
                let listed = HistoryList.Entry(
                    id: entry.id, space: space.id, spaceName: reached.name, url: entry.url,
                    title: entry.title,
                    lastVisitedAt: entry.lastVisitedAt.ISO8601Format(.init(includingFractionalSeconds: true)),
                    lastVisitTime: entry.lastVisitedAt.timeIntervalSince1970 * 1000)
                let searchable = "\(entry.title) \(host) \(url.path)"
                return (listed, searchable)
            }
        }
    }

    private func rankHistoryEntries(
        _ eligible: [(entry: HistoryList.Entry, searchableText: String)],
        rawQuery: String,
        terms: [Substring],
        limit: Int
    ) async -> [HistoryList.Entry] {
        var lexical: [HistoryList.Entry] = []
        var misses: [(entry: HistoryList.Entry, searchableText: String)] = []
        for item in eligible {
            let text = (item.entry.url + " " + item.entry.title).lowercased()
            if terms.allSatisfy({ text.contains($0) }) {
                lexical.append(item.entry)
            } else {
                misses.append(item)
            }
        }
        lexical.sort(by: Self.newerHistoryFirst)
        guard !rawQuery.isEmpty, lexical.count < limit, !misses.isEmpty else {
            return Array(lexical.prefix(limit))
        }
        let recentMisses = Array(misses.sorted { Self.newerHistoryFirst($0.entry, $1.entry) }.prefix(200))
        let candidates = recentMisses.map { (id: $0.entry.id.uuidString, text: $0.searchableText) }
        let scores = await BrowserLocalSemanticEngine.shared.score(query: rawQuery, candidates: candidates)
        let semantic = recentMisses.compactMap { item -> (entry: HistoryList.Entry, score: Float)? in
            guard let score = scores[item.entry.id.uuidString], score >= Self.semanticHistoryScoreThreshold else {
                return nil
            }
            return (item.entry, score)
        }
        .sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return Self.newerHistoryFirst(lhs.entry, rhs.entry)
        }
        .map(\.entry)
        return Array((lexical + semantic).prefix(limit))
    }

    private static func newerHistoryFirst(_ lhs: HistoryList.Entry, _ rhs: HistoryList.Entry) -> Bool {
        if lhs.lastVisitTime != rhs.lastVisitTime { return lhs.lastVisitTime > rhs.lastVisitTime }
        return lhs.id.uuidString < rhs.id.uuidString
    }

    /// Removes every visit to one address from an allowed, unlocked Space's
    /// history through the core, once the person agrees. History keeps an
    /// address without its fragment, so the comparison drops it, as the core
    /// does. An address the Space has no visit to removes nothing and asks
    /// nothing.
    func deleteHistory(_ call: BrowserAgentCall) async throws(BrowserAgentFailure) -> AgentToolResult {
        let deletion = try call.arguments(HistoryDeletion.self)
        let address = String(try Self.address(deletion.url).absoluteString.prefix { $0 != "#" })
        let space = try resolveSpace(deletion.space, call)
        guard space.groupHistory.contains(where: { $0.url == address }) else {
            return .data(HistoryDeletionReceipt(space: space.id, removed: 0))
        }
        let agentName = try allowedName(of: try connectedSession(call))
        let spaceName = try reach(call).spaces.first { $0.spaceID == space.id }?.name ?? ""
        try await approvals.approve(
            BrowserAgentHistoryDeletion(agentName: agentName, address: address, spaceName: spaceName),
            for: ObjectIdentifier(call.link))
        // The person may lock the Space, or stop allowing it, while asked.
        let current = try resolveSpace(deletion.space, call)
        guard let workspaceID = try reach(call).workspaceID else { throw .rejected(.agentsOff(AgentsOff())) }
        let before = current.groupHistory.count
        do {
            try core.send(RemoveHistoryAddress(workspaceID: workspaceID, spaceID: current.id, address: address))
        } catch {
            throw .rejected(error)
        }
        let removed = before - current.groupHistory.count
        if removed > 0 {
            await BrowserSemanticIndexStore.shared.remove(url: address, for: current.profileID)
        }
        return .data(HistoryDeletionReceipt(space: current.id, removed: removed))
    }

    // MARK: - Actions - Spaces

    /// Uses only this session's current unlocked reach; locked names never grant a capability.
    func resolveSpace(_ id: UUID?, _ call: BrowserAgentCall) throws(BrowserAgentFailure) -> SpaceModel {
        let reach = try reach(call)
        let activeID = application.stackedWindowIDs.compactMap { application.windowCoordinator.existingModel(for: $0) }
            .first { !$0.isTemporary }?.browser.selectedSpaceID
        let available = reach.spaces.filter { !$0.isLocked }
        let reached =
            id.flatMap { requested in available.first { $0.spaceID == requested } }
            ?? (id == nil ? (available.first { $0.spaceID == activeID } ?? available.first) : nil)
        guard let reached, let workspaceID = reach.workspaceID,
            let space = core.state.workspaces[workspaceID]?.spaces.model(reached.spaceID)
        else { throw .refused("The opening Space is unavailable. Choose an allowed, unlocked Space.") }
        return space
    }
}
