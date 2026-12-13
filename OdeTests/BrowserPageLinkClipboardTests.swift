import AppKit
import XCTest

@testable import Ode

@MainActor
final class BrowserPageLinkClipboardTests: XCTestCase {
    func testCopyLinkStripsTrackingOnlyWhenEnabled() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        let url = try XCTUnwrap(URL(string: "https://example.com/news?v=1&utm_source=mail&fbclid=xyz"))

        let cleaned = try XCTUnwrap(
            BrowserPageLinkClipboard.copyLink(url, cleansLinks: true, pasteboard: pasteboard)
        )
        XCTAssertEqual(cleaned.removedParameterCount, 2)
        XCTAssertEqual(cleaned.copiedText, "https://example.com/news?v=1")
        XCTAssertEqual(pasteboard.string(forType: .string), "https://example.com/news?v=1")

        let untouched = try XCTUnwrap(
            BrowserPageLinkClipboard.copyLink(url, cleansLinks: false, pasteboard: pasteboard)
        )
        XCTAssertEqual(untouched.removedParameterCount, 0)
        XCTAssertEqual(untouched.copiedText, url.absoluteString)
        XCTAssertEqual(pasteboard.string(forType: .string), url.absoluteString)
    }

    func testCopyMarkdownAndHighlightLinksCleanURLs() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        let url = try XCTUnwrap(URL(string: "https://www.amazon.com/dp/B001?k=ode&qid=123&sr=1-1&utm_medium=share"))

        let markdown = try XCTUnwrap(
            BrowserPageLinkClipboard.copyMarkdownLink(
                title: "Ode [Docs]",
                url: url,
                cleansLinks: true,
                pasteboard: pasteboard
            )
        )
        XCTAssertEqual(markdown.removedParameterCount, 3)
        XCTAssertEqual(markdown.copiedText, "[Ode [Docs\\]](https://www.amazon.com/dp/B001?k=ode)")
        XCTAssertEqual(pasteboard.string(forType: .string), markdown.copiedText)

        let highlight = try XCTUnwrap(
            BrowserPageLinkClipboard.copyHighlightLink(
                url: url,
                selection: BrowserTextFragmentSelection(text: "exact quote"),
                cleansLinks: true,
                pasteboard: pasteboard
            )
        )
        XCTAssertEqual(highlight.removedParameterCount, 3)
        XCTAssertEqual(highlight.copiedText, "https://www.amazon.com/dp/B001?k=ode#:~:text=exact%20quote")
        XCTAssertEqual(pasteboard.string(forType: .string), highlight.copiedText)
    }

    func testCopyMultipleLinksTotalsRemovedTrackers() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        let urls = [
            try XCTUnwrap(URL(string: "https://example.com/a?utm_source=x")),
            try XCTUnwrap(URL(string: "https://example.com/b?id=7&gclid=y&si=z")),
        ]

        let outcome = try XCTUnwrap(
            BrowserPageLinkClipboard.copyLinks(urls, cleansLinks: true, pasteboard: pasteboard)
        )
        XCTAssertEqual(outcome.removedParameterCount, 3)
        XCTAssertEqual(
            pasteboard.string(forType: .string),
            "https://example.com/a\nhttps://example.com/b?id=7"
        )
    }
}
