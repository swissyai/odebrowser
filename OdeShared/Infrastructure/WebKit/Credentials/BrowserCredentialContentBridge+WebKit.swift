import Foundation
import WebKit

// MARK: - Actions - WebKit

extension BrowserCredentialContentBridge {
    static let contentWorld = WKContentWorld.world(name: "com.odebrowser.ode.credentials")

    static func install(
        in userContentController: WKUserContentController,
        enabled: Bool = true,
        receive: @escaping @MainActor (WKScriptMessage) -> Void
    ) -> BrowserScriptMessageProxy {
        let proxy = BrowserScriptMessageProxy(receive: receive)
        userContentController.add(
            proxy,
            contentWorld: contentWorld,
            name: messageHandlerName
        )
        userContentController.addUserScript(
            WKUserScript(
                source: source(enabled: enabled),
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false,
                in: contentWorld
            )
        )
        return proxy
    }
}
