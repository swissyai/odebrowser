import WebKit
import XCTest

@testable import Ode

@MainActor
final class BrowserAutofillSessionTests: XCTestCase {
    private var retainedPools: [BrowserPagePool] = []

    override func tearDown() {
        retainedPools.removeAll()
        super.tearDown()
    }

    func testAddressAndPaymentCardFocusAndFillInIsolatedWorld() async throws {
        let page = try makePage()
        let url = try XCTUnwrap(URL(string: "https://shop.crest.test/checkout"))
        page.webView.loadSimulatedRequest(URLRequest(url: url), responseHTML: Self.checkoutDocument)
        try await waitUntil { page.completedNavigationCount == 1 }

        // Focus address field and fill full address including <select> country.
        let addressFocused = try await page.webView.callAsyncJavaScript(
            "return globalThis.__crestAutofillBridge?.focusForTesting(selector) === true;",
            arguments: ["selector": "#full-name"],
            in: nil,
            contentWorld: BrowserAutofillContentBridge.contentWorld
        )
        XCTAssertEqual(addressFocused as? Bool, true)
        try await waitUntil { page.autofillFillRequest?.kind == .address }
        let addressRequest = try XCTUnwrap(page.autofillFillRequest)
        XCTAssertFalse(addressRequest.requiresDeviceAuthentication)
        XCTAssertFalse(addressRequest.isCrossOriginFrame)

        let address = AutofillAddressDescriptor(
            spaceID: page.spaceID,
            label: "Home",
            fullName: "Ada Lovelace",
            streetLine1: "12 St James Sq",
            streetLine2: "Apt 4",
            city: "London",
            region: "LDN",
            postalCode: "SW1Y 4LB",
            countryCode: "GB",
            phone: "+44 20 7946 0000",
            email: "ada@example.com"
        )
        try await page.fillAddress(address, for: addressRequest.id)
        XCTAssertNil(page.autofillFillRequest)

        let filledAddress =
            try await page.webView.evaluateJavaScript(
                """
                [
                  document.querySelector('#full-name').value,
                  document.querySelector('#street1').value,
                  document.querySelector('#city').value,
                  document.querySelector('#country').value,
                  document.querySelector('#email').value
                ]
                """
            ) as? [String]
        XCTAssertEqual(filledAddress, ["Ada Lovelace", "12 St James Sq", "London", "GB", "ada@example.com"])

        // Focus payment card field and fill PAN, split/combined expiry, select month, and CVC.
        let cardFocused = try await page.webView.callAsyncJavaScript(
            "return globalThis.__crestAutofillBridge?.focusForTesting(selector) === true;",
            arguments: ["selector": "#card-number"],
            in: nil,
            contentWorld: BrowserAutofillContentBridge.contentWorld
        )
        XCTAssertEqual(cardFocused as? Bool, true)
        try await waitUntil { page.autofillFillRequest?.kind == .paymentCard }
        let cardRequest = try XCTUnwrap(page.autofillFillRequest)
        XCTAssertTrue(cardRequest.requiresDeviceAuthentication)

        let card = BrowserPaymentCard(
            descriptor: PaymentCardDescriptor(
                spaceID: page.spaceID,
                cardholderName: "Ada Lovelace",
                brand: .visa,
                last4: "1111",
                expirationMonth: 7,
                expirationYear: 2029
            ),
            cardNumber: "4111111111111111",
            securityCode: "842"
        )
        try await page.fillPaymentCard(card, for: cardRequest.id)
        XCTAssertNil(page.autofillFillRequest)

        let filledCard =
            try await page.webView.evaluateJavaScript(
                """
                [
                  document.querySelector('#card-number').value,
                  document.querySelector('#card-exp').value,
                  document.querySelector('#card-exp-month').value,
                  document.querySelector('#card-exp-year').value,
                  document.querySelector('#card-cvc').value
                ]
                """
            ) as? [String]
        XCTAssertEqual(filledCard, ["4111111111111111", "07/29", "07", "2029", "842"])
    }

    func testUntrustedEventsInsecurePagesAndExtensionSuppressionRefuseAutofill() async throws {
        let core = OdeCore()
        var passwordExtensionActive = false
        let session = BrowserAutofillSession(
            spaceID: UUID(),
            core: core,
            supportsAccess: true,
            isCredentialAccessEnabled: true,
            allowsAddresses: true,
            allowsPaymentCards: true,
            isSuppressedByExtension: { passwordExtensionActive }
        )
        let secureFrame = BrowserContentFrame(
            isMainFrame: true, securityProtocol: "https", host: "shop.crest.test", port: 443,
            handle: "main" as NSString)
        let insecureFrame = BrowserContentFrame(
            isMainFrame: true, securityProtocol: "http", host: "shop.crest.test", port: 80,
            handle: "main" as NSString)
        let crossOriginPaymentFrame = BrowserContentFrame(
            isMainFrame: false, securityProtocol: "https", host: "js.stripe.test", port: 443,
            handle: "stripe-frame" as NSString)
        let httpsURL = try XCTUnwrap(URL(string: "https://shop.crest.test/checkout"))
        let httpURL = try XCTUnwrap(URL(string: "http://shop.crest.test/checkout"))

        // Untrusted event is refused.
        session.receive(
            ["version": 1, "event": "focus", "kind": "payment_card", "formID": "f1", "trusted": false],
            from: secureFrame, topLevelURL: httpsURL
        )
        XCTAssertNil(session.fillRequest)

        // Insecure page is refused.
        session.receive(
            ["version": 1, "event": "focus", "kind": "payment_card", "formID": "f1", "trusted": true],
            from: insecureFrame, topLevelURL: httpURL
        )
        XCTAssertNil(session.fillRequest)

        // Cross-origin secure payment iframe is allowed and fills ONLY that iframe handle.
        session.receive(
            ["version": 1, "event": "focus", "kind": "payment_card", "formID": "iframe-form", "trusted": true],
            from: crossOriginPaymentFrame, topLevelURL: httpsURL
        )
        let iframeRequest = try XCTUnwrap(session.fillRequest)
        XCTAssertTrue(iframeRequest.isCrossOriginFrame)
        XCTAssertTrue(iframeRequest.requiresDeviceAuthentication)
        XCTAssertNil(iframeRequest.fieldRect)

        var evaluatedFrameHandle: String?
        let card = BrowserPaymentCard(
            descriptor: PaymentCardDescriptor(
                spaceID: session.spaceID, cardholderName: "Ada", brand: .visa, last4: "1111",
                expirationMonth: 5, expirationYear: 2028),
            cardNumber: "4111111111111111", securityCode: "123"
        )
        try await session.fillPaymentCard(card, for: iframeRequest.id) { _, _, frame in
            evaluatedFrameHandle = frame.handle as? String
            return true
        }
        XCTAssertEqual(evaluatedFrameHandle, "stripe-frame")

        // Activating 1Password/Bitwarden extension immediately silences prompts.
        passwordExtensionActive = true
        session.receive(
            ["version": 1, "event": "focus", "kind": "address", "formID": "f2", "trusted": true],
            from: secureFrame, topLevelURL: httpsURL
        )
        XCTAssertNil(session.fillRequest)

        // Turning off Use Ode Passwords silences both addresses and payment cards.
        passwordExtensionActive = false
        session.setCredentialAccessEnabled(false)
        session.receive(
            ["version": 1, "event": "focus", "kind": "address", "formID": "f3", "trusted": true],
            from: secureFrame, topLevelURL: httpsURL
        )
        XCTAssertNil(session.fillRequest)
    }

    private func makePage() throws -> BrowserPage {
        let tab = TabState.Seed.startPage()
        let space = SpaceState.Seed(
            name: "Checkout",
            symbol: "circle",
            accent: .indigo,
            folders: [],
            tabs: [tab]
        )
        let browser = BrowserStore.hostingPages(SessionState.Seed(spaces: [space]))
        let pool = BrowserPagePool(browser: browser, usesEphemeralWebsiteDataStores: true)
        pool.present(tab: tab.id, in: space.id)
        retainedPools.append(pool)
        return try XCTUnwrap(pool.activePage)
    }

    private func waitUntil(
        timeout: Duration = .seconds(5),
        condition: @MainActor () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now >= deadline {
                XCTFail("Timed out waiting for autofill condition.")
                return
            }
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    private static let checkoutDocument = """
        <!doctype html>
        <html>
        <body>
          <form id="shipping-form">
            <input id="full-name" autocomplete="name" type="text" />
            <input id="street1" autocomplete="address-line1" type="text" />
            <input id="city" autocomplete="address-level2" type="text" />
            <select id="country" autocomplete="country">
              <option value="US">United States</option>
              <option value="GB">United Kingdom</option>
            </select>
            <input id="email" autocomplete="email" type="email" />
          </form>
          <form id="payment-form">
            <input id="card-number" name="cardnumber" type="text" />
            <input id="card-exp" name="exp-date" placeholder="MM/YY" type="text" />
            <select id="card-exp-month" autocomplete="cc-exp-month">
              <option value="06">06</option>
              <option value="07">07</option>
            </select>
            <input id="card-exp-year" autocomplete="cc-exp-year" type="text" />
            <input id="card-cvc" name="cvv" type="text" />
          </form>
        </body>
        </html>
        """
}
