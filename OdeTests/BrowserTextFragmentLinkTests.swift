import XCTest

@testable import Ode

final class BrowserTextFragmentLinkTests: XCTestCase {
    func testShortQuoteEncodesSpecialCharactersAndStripsTrackingParameters() throws {
        let url = try XCTUnwrap(URL(string: "https://example.com/article?id=42&utm_source=feed&fbclid=abc#old"))
        let selection = BrowserTextFragmentSelection(text: "foo-bar, baz & qux 100%")

        let result = try XCTUnwrap(BrowserTextFragmentLink.generate(for: url, selection: selection))

        XCTAssertEqual(result.removedParameterCount, 2)
        XCTAssertEqual(
            result.url.absoluteString,
            "https://example.com/article?id=42#:~:text=foo%2Dbar%2C%20baz%20%26%20qux%20100%25"
        )
    }

    func testDisabledLinkCleaningPreservesTrackingParametersInTextFragment() throws {
        let url = try XCTUnwrap(URL(string: "https://example.com/article?utm_source=feed"))
        let selection = BrowserTextFragmentSelection(text: "Quoted words")

        let result = try XCTUnwrap(
            BrowserTextFragmentLink.generate(for: url, selection: selection, cleansLinks: false)
        )

        XCTAssertEqual(result.removedParameterCount, 0)
        XCTAssertEqual(
            result.url.absoluteString,
            "https://example.com/article?utm_source=feed#:~:text=Quoted%20words"
        )
    }

    func testWholeWordBoundaryExpansionCompletesPartialStartAndEndWords() throws {
        let url = try XCTUnwrap(URL(string: "https://example.com/post"))
        let selection = BrowserTextFragmentSelection(
            text: "uick brown fo",
            precedingText: "The q",
            followingText: "x jumps over"
        )

        let result = try XCTUnwrap(BrowserTextFragmentLink.generate(for: url, selection: selection))

        XCTAssertEqual(
            result.url.absoluteString,
            "https://example.com/post#:~:text=quick%20brown%20fox"
        )
    }

    func testLongOrMultiParagraphSelectionUsesStartAndEndRangeSyntax() throws {
        let url = try XCTUnwrap(URL(string: "https://example.com/essay"))
        let longSelection = BrowserTextFragmentSelection(
            text: "one two three four five six seven eight nine ten eleven twelve thirteen fourteen"
        )

        let longResult = try XCTUnwrap(BrowserTextFragmentLink.generate(for: url, selection: longSelection))
        XCTAssertEqual(
            longResult.url.absoluteString,
            "https://example.com/essay#:~:text=one%20two%20three%20four%20five,ten%20eleven%20twelve%20thirteen%20fourteen"
        )

        let multiParagraph = BrowserTextFragmentSelection(
            text: "First line words here.\n\nSecond paragraph ends cleanly now."
        )
        let paragraphResult = try XCTUnwrap(BrowserTextFragmentLink.generate(for: url, selection: multiParagraph))
        XCTAssertEqual(
            paragraphResult.url.absoluteString,
            "https://example.com/essay#:~:text=First%20line%20words%20here.,Second%20paragraph%20ends%20cleanly%20now."
        )
    }

    func testDisambiguationAddsPrefixAndSuffixOnlyWhenNeeded() throws {
        let url = try XCTUnwrap(URL(string: "https://example.com/doc"))
        let doc = "Alpha shared quote one. Beta shared quote two. Beta shared quote three."
        let selection = BrowserTextFragmentSelection(
            text: "shared quote",
            precedingText: "Beta",
            followingText: "three."
        )

        let result = try XCTUnwrap(
            BrowserTextFragmentLink.generate(for: url, selection: selection, documentText: doc)
        )

        XCTAssertEqual(
            result.url.absoluteString,
            "https://example.com/doc#:~:text=Beta-,shared%20quote,-three."
        )
    }

    func testNonWebSchemesAndEmptySelectionsReturnNil() throws {
        let fileURL = try XCTUnwrap(URL(string: "file:///tmp/page.html"))
        XCTAssertNil(
            BrowserTextFragmentLink.generate(for: fileURL, selection: BrowserTextFragmentSelection(text: "Hello")))

        let webURL = try XCTUnwrap(URL(string: "https://example.com"))
        XCTAssertNil(
            BrowserTextFragmentLink.generate(for: webURL, selection: BrowserTextFragmentSelection(text: "   \n  ")))
    }
}
