import UIKit

@MainActor
enum BrowserPageLinkClipboard {
    // MARK: - Actions - Copying

    @discardableResult
    static func copy(_ urls: [URL]) -> Bool {
        copyLinks(urls) != nil
    }

    @discardableResult
    static func copy(_ url: URL?) -> Bool {
        copyLink(url) != nil
    }

    @discardableResult
    static func copyLinks(
        _ urls: [URL],
        cleansLinks: Bool = BrowserAppPreferenceStore.shared.cleanCopiedLinks
    ) -> BrowserLinkCopyOutcome? {
        guard !urls.isEmpty else { return nil }
        let cleaned = urls.map { BrowserLinkSanitizer.sanitize($0, cleansLinks: cleansLinks) }
        let payload = cleaned.map(\.url.absoluteString).joined(separator: "\n")
        let removedCount = cleaned.reduce(0) { $0 + $1.removedParameterCount }
        UIPasteboard.general.string = payload
        return BrowserLinkCopyOutcome(copiedText: payload, removedParameterCount: removedCount)
    }

    @discardableResult
    static func copyLink(
        _ url: URL?,
        cleansLinks: Bool = BrowserAppPreferenceStore.shared.cleanCopiedLinks
    ) -> BrowserLinkCopyOutcome? {
        guard let url else { return nil }
        let cleaned = BrowserLinkSanitizer.sanitize(url, cleansLinks: cleansLinks)
        UIPasteboard.general.url = cleaned.url
        return BrowserLinkCopyOutcome(
            copiedText: cleaned.url.absoluteString,
            removedParameterCount: cleaned.removedParameterCount
        )
    }

    @discardableResult
    static func copyMarkdownLink(
        title: String,
        url: URL?,
        cleansLinks: Bool = BrowserAppPreferenceStore.shared.cleanCopiedLinks
    ) -> BrowserLinkCopyOutcome? {
        guard let url else { return nil }
        let formatted = BrowserLinkSanitizer.markdownLink(title: title, url: url, cleansLinks: cleansLinks)
        UIPasteboard.general.string = formatted.text
        return BrowserLinkCopyOutcome(
            copiedText: formatted.text,
            removedParameterCount: formatted.cleaned.removedParameterCount
        )
    }
}
