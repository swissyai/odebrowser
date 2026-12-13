import WebKit
import XCTest

@testable import Ode

@MainActor
final class BrowserFindAndReplaceTests: XCTestCase {
    func testSessionReplacePresentationFocusTargetAndDismissal() {
        let session = BrowserFindSession()
        let executor = FindExecutorStub()

        session.presentReplace(hasLoadedPage: true)
        XCTAssertTrue(session.isPresented)
        XCTAssertTrue(session.isReplacePresented)
        XCTAssertEqual(session.focusTarget, .query)

        session.find("alpha", using: executor)
        session.setReplacement("beta")
        session.recordReplace(BrowserFindReplaceOutcome(replacedCount: 1, remainingEditableMatches: 0))
        XCTAssertEqual(session.replaceFeedback?.replacedCount, 1)

        session.toggleReplace()
        XCTAssertFalse(session.isReplacePresented)
        XCTAssertNil(session.replaceFeedback)

        session.toggleReplace()
        XCTAssertTrue(session.isReplacePresented)
        XCTAssertEqual(session.focusTarget, .replacement)

        session.dismiss(using: executor)
        XCTAssertFalse(session.isPresented)
        XCTAssertFalse(session.isReplacePresented)
        XCTAssertEqual(session.replacement, "")
        XCTAssertNil(session.replaceFeedback)
    }

    func testReplaceNextAndReplaceAllUpdateEditableControlsAndDispatchInputEvents() async throws {
        let webView = try await loadedWebView(
            html: """
                <!doctype html>
                <html><body>
                  <p id="static">foo outside input</p>
                  <input id="txt" type="text" value="foo one foo">
                  <textarea id="ta">second foo</textarea>
                  <div id="ce" contenteditable="true">third foo here</div>
                  <input id="pw" type="password" value="foo secret">
                  <input id="hid" type="text" hidden value="foo hidden">
                  <script>
                    window.__events = [];
                    for (const id of ["txt", "ta", "ce", "pw", "hid"]) {
                      const el = document.getElementById(id);
                      el.addEventListener("input", () => window.__events.push(id + ":input"));
                      el.addEventListener("change", () => window.__events.push(id + ":change"));
                    }
                  </script>
                </body></html>
                """)

        // Replace Next replaces one occurrence and advances past replacement containing the query.
        let firstRaw = try await webView.callAsyncJavaScript(
            BrowserFindAndReplaceScript.source,
            arguments: [
                "query": "foo", "replacement": "foobar", "mode": BrowserFindReplaceMode.next.name,
                "caseSensitive": false,
            ],
            in: nil,
            contentWorld: .defaultClient
        )
        let first = BrowserFindAndReplaceScript.decodeOutcome(firstRaw)
        XCTAssertEqual(first.replacedCount, 1)
        XCTAssertEqual(first.remainingEditableMatches, 3)

        let secondRaw = try await webView.callAsyncJavaScript(
            BrowserFindAndReplaceScript.source,
            arguments: [
                "query": "foo", "replacement": "foobar", "mode": BrowserFindReplaceMode.next.name,
                "caseSensitive": false,
            ],
            in: nil,
            contentWorld: .defaultClient
        )
        let second = BrowserFindAndReplaceScript.decodeOutcome(secondRaw)
        XCTAssertEqual(second.replacedCount, 1)
        XCTAssertEqual(second.remainingEditableMatches, 2)

        let inputAfterNext = try await webView.evaluateJavaScript("document.getElementById('txt').value") as? String
        XCTAssertEqual(inputAfterNext, "foobar one foobar")

        // Replace All updates remaining textarea and contenteditable, skipping password, hidden, and static text.
        let allRaw = try await webView.callAsyncJavaScript(
            BrowserFindAndReplaceScript.source,
            arguments: [
                "query": "foo", "replacement": "qux", "mode": BrowserFindReplaceMode.all.name, "caseSensitive": false,
            ],
            in: nil,
            contentWorld: .defaultClient
        )
        let all = BrowserFindAndReplaceScript.decodeOutcome(allRaw)
        XCTAssertEqual(all.replacedCount, 4)
        XCTAssertEqual(all.remainingEditableMatches, 0)

        let state =
            try await webView.evaluateJavaScript(
                """
                ({
                  staticText: document.getElementById('static').textContent,
                  ta: document.getElementById('ta').value,
                  ce: document.getElementById('ce').textContent,
                  pw: document.getElementById('pw').value,
                  hid: document.getElementById('hid').value,
                  events: window.__events
                })
                """) as? [String: Any]

        XCTAssertEqual(state?["staticText"] as? String, "foo outside input")
        XCTAssertEqual(state?["ta"] as? String, "second qux")
        XCTAssertEqual(state?["ce"] as? String, "third qux here")
        XCTAssertEqual(state?["pw"] as? String, "foo secret")
        XCTAssertEqual(state?["hid"] as? String, "foo hidden")

        let events = try XCTUnwrap(state?["events"] as? [String])
        XCTAssertTrue(events.contains("txt:input"))
        XCTAssertTrue(events.contains("txt:change"))
        XCTAssertTrue(events.contains("ta:input"))
        XCTAssertTrue(events.contains("ta:change"))
        XCTAssertTrue(events.contains("ce:input"))
        XCTAssertTrue(events.contains("ce:change"))
        XCTAssertFalse(events.contains("pw:input"))
        XCTAssertFalse(events.contains("hid:input"))
    }

    func testReplaceReportsZeroWhenNoEditableMatchesExist() async throws {
        let webView = try await loadedWebView(html: "<!doctype html><html><body><input value='abc'></body></html>")
        let raw = try await webView.callAsyncJavaScript(
            BrowserFindAndReplaceScript.source,
            arguments: [
                "query": "missing", "replacement": "xyz", "mode": BrowserFindReplaceMode.all.name,
                "caseSensitive": false,
            ],
            in: nil,
            contentWorld: .defaultClient
        )
        let outcome = BrowserFindAndReplaceScript.decodeOutcome(raw)
        XCTAssertEqual(outcome, BrowserFindReplaceOutcome(replacedCount: 0, remainingEditableMatches: 0))
        XCTAssertTrue(outcome.isFailure)
    }

    private func loadedWebView(html: String) async throws -> WKWebView {
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
        let delegate = NavigationLoadDelegate()
        webView.navigationDelegate = delegate
        try await withCheckedThrowingContinuation { continuation in
            delegate.continuation = continuation
            webView.loadHTMLString(html, baseURL: URL(string: "https://example.com"))
        }
        return webView
    }
}

@MainActor
private final class NavigationLoadDelegate: NSObject, WKNavigationDelegate {
    var continuation: CheckedContinuation<Void, any Error>?

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        continuation?.resume()
        continuation = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        continuation?.resume(throwing: error)
        continuation = nil
    }
}

@MainActor
private final class FindExecutorStub: BrowserFindExecuting {
    func performFind(
        _ query: String,
        configuration: BrowserFindConfiguration,
        completion: @escaping @MainActor (BrowserFindResult) -> Void
    ) {
        completion(BrowserFindResult(matchFound: !query.isEmpty))
    }
}
