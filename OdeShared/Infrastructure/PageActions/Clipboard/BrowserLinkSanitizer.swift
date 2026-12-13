import Foundation

// MARK: - Types

/// A sanitized URL and the number of tracking query parameters removed.
struct BrowserCleanedLink: Equatable, Sendable {
    let url: URL
    let removedParameterCount: Int

    var wasCleaned: Bool { removedParameterCount > 0 }
}

/// The payload written to the clipboard when copying links, Markdown links, or
/// highlight links.
struct BrowserLinkCopyOutcome: Equatable, Sendable {
    let copiedText: String
    let removedParameterCount: Int

    var wasCleaned: Bool { removedParameterCount > 0 }
}

/// Cleans tracking parameters from copied or shared web links through
/// OdeCore's `CleanWebLink` query.
struct BrowserLinkSanitizer {
    // MARK: - Actions - Cleaning

    /// Returns `url` cleaned of tracking parameters when `cleansLinks` is true.
    static func sanitize(_ url: URL, cleansLinks: Bool) -> BrowserCleanedLink {
        guard cleansLinks,
            let answer = try? OdeCore.answer(CleanWebLink(url: url.absoluteString)),
            let cleanedURL = URL(string: answer.url)
        else {
            return BrowserCleanedLink(url: url, removedParameterCount: 0)
        }
        return BrowserCleanedLink(url: cleanedURL, removedParameterCount: answer.removedParameterCount)
    }

    /// Returns `url` cleaned according to the user's current `cleanCopiedLinks`
    /// preference.
    @MainActor
    static func sanitize(_ url: URL) -> BrowserCleanedLink {
        sanitize(url, cleansLinks: BrowserAppPreferenceStore.shared.cleanCopiedLinks)
    }

    /// Formats `title` and `url` as a Markdown link `[title](url)`, escaping
    /// brackets and sanitizing the URL when `cleansLinks` is true.
    static func markdownLink(
        title: String,
        url: URL,
        cleansLinks: Bool
    ) -> (text: String, cleaned: BrowserCleanedLink) {
        let cleaned = sanitize(url, cleansLinks: cleansLinks)
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedLabel = trimmedTitle.isEmpty ? (cleaned.url.host() ?? cleaned.url.absoluteString) : trimmedTitle
        let escapedLabel =
            resolvedLabel
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "]", with: "\\]")
        return ("[\(escapedLabel)](\(cleaned.url.absoluteString))", cleaned)
    }
}
