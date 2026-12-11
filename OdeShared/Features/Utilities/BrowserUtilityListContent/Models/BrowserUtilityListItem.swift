import SwiftUI

enum BrowserUtilityListItem: Identifiable, Sendable {
    case archive(ArchivedTabState)
    case history(HistoryPlace)
    case download(DownloadState)
    case screenshot(BrowserRecentScreenshot)

    var id: BrowserUtilityListItemID {
        switch self {
        case .archive(let item): .archive(item.tab.id)
        case .history(let item): .history(item.url)
        case .download(let item): .download(item.id)
        case .screenshot(let item): .screenshot(item.id)
        }
    }

    var date: Date {
        switch self {
        case .archive(let item): item.archivedAt
        case .history(let item): item.lastVisitedAt
        case .download(let item): item.createdAt
        case .screenshot(let item): item.capturedAt
        }
    }

    /// Whether a search for `query` finds the item by its words: an empty
    /// search finds every item.
    func matches(_ query: String) -> Bool {
        guard !query.isEmpty else { return true }
        switch self {
        case .archive(let archived):
            return archived.tab.shownTitle.localizedStandardContains(query)
                || archived.tab.url?.localizedStandardContains(query) == true
        case .history(let place):
            return place.title.localizedStandardContains(query)
                || place.url.localizedStandardContains(query)
        case .download(let download):
            return download.filename.localizedStandardContains(query)
                || BrowserDownloadRowPresentation.status(of: download)
                    .resolvedForSearch()
                    .localizedStandardContains(query)
        case .screenshot(let screenshot):
            return screenshot.matches(query)
        }
    }
}

enum BrowserUtilityListItemID: Hashable, Sendable {
    case archive(UUID)
    case history(String)
    case download(UUID)
    case screenshot(URL)
}

struct BrowserUtilityListSection: Identifiable, Sendable {
    let timeframe: BrowserUtilityTimeSection
    let items: [BrowserUtilityListItem]
    var site: String? = nil

    var id: String { site.map { "site:" + $0 } ?? timeframe.id }
}

extension EnvironmentValues {
    /// The images the tabs a utility list shows wear, which the list's host
    /// reads from the core's read model.
    @Entry var browserFavicons: FaviconAssets? = nil
}
