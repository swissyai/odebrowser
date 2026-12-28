import Foundation
import WebKit

// MARK: - Actions - WebKit

extension BrowserAutofillContentBridge {
    static let contentWorld = WKContentWorld.world(name: "com.odebrowser.ode.autofill")

    static func install(
        in userContentController: WKUserContentController,
        addressesEnabled: Bool,
        paymentCardsEnabled: Bool,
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
                source: source(
                    addressesEnabled: addressesEnabled,
                    paymentCardsEnabled: paymentCardsEnabled
                ),
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false,
                in: contentWorld
            )
        )
        return proxy
    }
}
