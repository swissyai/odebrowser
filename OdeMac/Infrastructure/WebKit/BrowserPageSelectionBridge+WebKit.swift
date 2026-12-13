import Foundation
import WebKit

/// Installs Ode's main-frame selection bridge in a dedicated WebKit content
/// world so the page cannot observe or intercept selection extraction.
extension BrowserPageSelectionBridge {
    static let contentWorld = WKContentWorld.world(name: "com.odebrowser.ode.page-selection")

    static func install(
        in userContentController: WKUserContentController,
        receive: @escaping @MainActor (WKScriptMessage) -> Void
    ) -> BrowserScriptMessageProxy {
        let proxy = BrowserScriptMessageProxy(receive: receive)
        userContentController.add(proxy, contentWorld: contentWorld, name: messageHandlerName)
        userContentController.addUserScript(
            WKUserScript(
                source: source,
                injectionTime: .atDocumentEnd,
                forMainFrameOnly: true,
                in: contentWorld
            )
        )
        return proxy
    }
}
