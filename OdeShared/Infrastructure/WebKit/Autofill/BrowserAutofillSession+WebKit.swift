import Foundation
import WebKit

// MARK: - Actions - WebKit

extension BrowserAutofillSession {
    func receive(_ scriptMessage: WKScriptMessage, in webView: WKWebView) {
        guard scriptMessage.webView === webView,
            scriptMessage.name == BrowserAutofillContentBridge.messageHandlerName
        else { return }
        let origin = scriptMessage.frameInfo.securityOrigin
        receive(
            scriptMessage.body,
            from: BrowserContentFrame(
                isMainFrame: scriptMessage.frameInfo.isMainFrame,
                securityProtocol: origin.protocol,
                host: origin.host,
                port: origin.port,
                handle: scriptMessage.frameInfo
            ),
            topLevelURL: webView.url
        )
    }

    func fillAddress(
        _ address: AutofillAddressDescriptor,
        for requestID: UUID,
        in webView: WKWebView
    ) async throws {
        try await fillAddress(address, for: requestID, evaluate: Self.evaluator(in: webView))
    }

    func fillPaymentCard(
        _ card: BrowserPaymentCard,
        for requestID: UUID,
        in webView: WKWebView
    ) async throws {
        try await fillPaymentCard(card, for: requestID, evaluate: Self.evaluator(in: webView))
    }

    static func evaluator(in webView: WKWebView) -> Evaluate {
        { [weak webView] body, arguments, frame in
            guard let webView, let frameInfo = frame.handle as? WKFrameInfo else {
                throw BrowserAutofillFillError.formChanged
            }
            return try await webView.callAsyncJavaScript(
                body,
                arguments: arguments,
                in: frameInfo,
                contentWorld: BrowserAutofillContentBridge.contentWorld
            )
        }
    }
}
