import Foundation
import Observation

/// On-device store and cooldown-gated fetcher for local-first RSS/Atom/GitHub
/// Live Folders. Refreshes only when a folder is visible or explicitly refreshed.
@Observable
@MainActor
final class BrowserLiveFolderStore {
    static let shared = BrowserLiveFolderStore()
    static let defaultCooldown: TimeInterval = 15 * 60
    private static let defaultStorageKey = "ode.liveFolders.subscriptions.v1"

    private let defaults: UserDefaults
    private let storageKey: String
    private(set) var subscriptions: [UUID: BrowserLiveFolderSubscription]
    private(set) var refreshingFolderIDs: Set<UUID> = []

    init(defaults: UserDefaults = .standard, storageKey: String = BrowserLiveFolderStore.defaultStorageKey) {
        self.defaults = defaults
        self.storageKey = storageKey
        self.subscriptions = Self.load(defaults: defaults, storageKey: storageKey)
    }

    func subscription(for folderID: UUID) -> BrowserLiveFolderSubscription? {
        subscriptions[folderID]
    }

    @discardableResult
    func subscribe(folderID: UUID, rawInput: String) throws -> BrowserLiveFolderSubscription {
        let resolved = try BrowserLiveFolderURLNormalizer.resolve(rawInput)
        let existing = subscriptions[folderID]
        let keepsItems = existing?.feedURL == resolved.url
        let subscription = BrowserLiveFolderSubscription(
            folderID: folderID,
            feedURL: resolved.url,
            displayLabel: resolved.label,
            lastRefreshedAt: keepsItems ? existing?.lastRefreshedAt : nil,
            items: keepsItems ? (existing?.items ?? []) : [],
            lastError: nil
        )
        subscriptions[folderID] = subscription
        persist()
        return subscription
    }

    func unsubscribe(folderID: UUID) {
        subscriptions.removeValue(forKey: folderID)
        refreshingFolderIDs.remove(folderID)
        persist()
    }

    func shouldRefresh(
        folderID: UUID,
        now: Date = Date(),
        cooldown: TimeInterval = BrowserLiveFolderStore.defaultCooldown
    ) -> Bool {
        guard let subscription = subscriptions[folderID] else { return false }
        guard !refreshingFolderIDs.contains(folderID) else { return false }
        guard let lastRefreshedAt = subscription.lastRefreshedAt else { return true }
        return now.timeIntervalSince(lastRefreshedAt) >= cooldown
    }

    func recordRefreshSuccess(
        folderID: UUID,
        items: [BrowserLiveFolderFeedItem],
        refreshedAt: Date = Date()
    ) {
        guard var subscription = subscriptions[folderID] else { return }
        subscription.items = items
        subscription.lastRefreshedAt = refreshedAt
        subscription.lastError = nil
        subscriptions[folderID] = subscription
        persist()
    }

    func recordRefreshFailure(
        folderID: UUID,
        message: String,
        attemptedAt: Date = Date()
    ) {
        guard var subscription = subscriptions[folderID] else { return }
        subscription.lastRefreshedAt = attemptedAt
        subscription.lastError = message
        subscriptions[folderID] = subscription
        persist()
    }

    func refresh(
        folderID: UUID,
        force: Bool = false,
        now: Date = Date(),
        cooldown: TimeInterval = BrowserLiveFolderStore.defaultCooldown,
        fetcher: (@Sendable (URL) async throws -> Data)? = nil
    ) async {
        guard let subscription = subscriptions[folderID] else { return }
        guard force || shouldRefresh(folderID: folderID, now: now, cooldown: cooldown) else { return }
        guard !refreshingFolderIDs.contains(folderID) else { return }

        refreshingFolderIDs.insert(folderID)
        defer { refreshingFolderIDs.remove(folderID) }

        let targetURL = subscription.feedURL
        let fetch = fetcher ?? Self.defaultFetch
        do {
            let data = try await fetch(targetURL)
            let parsed = BrowserLiveFolderFeedParser.parse(data: data, baseURL: targetURL)
            guard !parsed.isEmpty else {
                recordRefreshFailure(
                    folderID: folderID,
                    message: BrowserLiveFolderError.emptyFeed.localizedDescription,
                    attemptedAt: now
                )
                return
            }
            recordRefreshSuccess(folderID: folderID, items: parsed, refreshedAt: now)
        } catch {
            recordRefreshFailure(
                folderID: folderID,
                message: error.localizedDescription,
                attemptedAt: now
            )
        }
    }

    private static let defaultFetch: @Sendable (URL) async throws -> Data = { url in
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue(
            "application/atom+xml, application/rss+xml, application/xml, text/xml;q=0.9",
            forHTTPHeaderField: "Accept"
        )
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw BrowserLiveFolderError.requestFailed("Feed returned HTTP \(http.statusCode).")
        }
        return data
    }

    private func persist() {
        let values = Array(subscriptions.values)
        guard let encoded = try? JSONEncoder().encode(values) else { return }
        defaults.set(encoded, forKey: storageKey)
    }

    private static func load(defaults: UserDefaults, storageKey: String) -> [UUID: BrowserLiveFolderSubscription] {
        guard let data = defaults.data(forKey: storageKey),
            let decoded = try? JSONDecoder().decode([BrowserLiveFolderSubscription].self, from: data)
        else {
            return [:]
        }
        return Dictionary(uniqueKeysWithValues: decoded.map { ($0.folderID, $0) })
    }
}
