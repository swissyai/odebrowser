import AppKit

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

    /// Copies `urls` to `pasteboard`, stripping tracking parameters when
    /// `cleansLinks` is true.
    @discardableResult
    static func copyLinks(
        _ urls: [URL],
        cleansLinks: Bool = BrowserAppPreferenceStore.shared.cleanCopiedLinks,
        pasteboard: NSPasteboard = .general
    ) -> BrowserLinkCopyOutcome? {
        guard !urls.isEmpty else { return nil }
        let cleaned = urls.map { BrowserLinkSanitizer.sanitize($0, cleansLinks: cleansLinks) }
        let payload = cleaned.map(\.url.absoluteString).joined(separator: "\n")
        let removedCount = cleaned.reduce(0) { $0 + $1.removedParameterCount }
        guard write(payload, to: pasteboard) else { return nil }
        return BrowserLinkCopyOutcome(copiedText: payload, removedParameterCount: removedCount)
    }

    /// Copies `url` to `pasteboard`, stripping tracking parameters when
    /// `cleansLinks` is true.
    @discardableResult
    static func copyLink(
        _ url: URL?,
        cleansLinks: Bool = BrowserAppPreferenceStore.shared.cleanCopiedLinks,
        pasteboard: NSPasteboard = .general
    ) -> BrowserLinkCopyOutcome? {
        guard let url else { return nil }
        let cleaned = BrowserLinkSanitizer.sanitize(url, cleansLinks: cleansLinks)
        let payload = cleaned.url.absoluteString
        guard write(payload, to: pasteboard) else { return nil }
        return BrowserLinkCopyOutcome(copiedText: payload, removedParameterCount: cleaned.removedParameterCount)
    }

    /// Copies `[title](url)` to `pasteboard`, stripping tracking parameters when
    /// `cleansLinks` is true.
    @discardableResult
    static func copyMarkdownLink(
        title: String,
        url: URL?,
        cleansLinks: Bool = BrowserAppPreferenceStore.shared.cleanCopiedLinks,
        pasteboard: NSPasteboard = .general
    ) -> BrowserLinkCopyOutcome? {
        guard let url else { return nil }
        let formatted = BrowserLinkSanitizer.markdownLink(title: title, url: url, cleansLinks: cleansLinks)
        guard write(formatted.text, to: pasteboard) else { return nil }
        return BrowserLinkCopyOutcome(
            copiedText: formatted.text,
            removedParameterCount: formatted.cleaned.removedParameterCount
        )
    }

    /// Generates and copies a `#:~:text=` highlight link for `url` and `selection`.
    @discardableResult
    static func copyHighlightLink(
        url: URL?,
        selection: BrowserTextFragmentSelection,
        documentText: String? = nil,
        cleansLinks: Bool = BrowserAppPreferenceStore.shared.cleanCopiedLinks,
        pasteboard: NSPasteboard = .general
    ) -> BrowserLinkCopyOutcome? {
        guard let url,
            let result = BrowserTextFragmentLink.generate(
                for: url,
                selection: selection,
                documentText: documentText,
                cleansLinks: cleansLinks
            )
        else { return nil }
        let payload = result.url.absoluteString
        guard write(payload, to: pasteboard) else { return nil }
        return BrowserLinkCopyOutcome(copiedText: payload, removedParameterCount: result.removedParameterCount)
    }

    private static func write(_ text: String, to pasteboard: NSPasteboard) -> Bool {
        pasteboard.clearContents()
        return pasteboard.setString(text, forType: .string)
    }
}
