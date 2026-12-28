import Foundation
import XCTest

@testable import Ode

@MainActor
final class KeychainAutofillVaultTests: XCTestCase {
    func testNamespaceSeparatesAddressesAndCardsAndLabels() {
        let spaceID = UUID()
        let addressService = CredentialKeychainNamespace.addressService(for: spaceID, prefix: "test.ode")
        let cardService = CredentialKeychainNamespace.paymentCardService(for: spaceID, prefix: "test.ode")

        XCTAssertTrue(addressService.hasSuffix(".autofill-address"))
        XCTAssertTrue(cardService.hasSuffix(".autofill-card"))
        XCTAssertNotEqual(addressService, cardService)
        XCTAssertEqual(CredentialKeychainNamespace.itemLabel(forService: addressService), "Ode Address")
        XCTAssertEqual(CredentialKeychainNamespace.itemLabel(forService: cardService), "Ode Payment Card")
        XCTAssertEqual(
            CredentialKeychainNamespace.itemLabel(
                forService: CredentialKeychainNamespace.service(for: spaceID, prefix: "test.ode")),
            "Ode Password"
        )
    }

    func testPaymentCardMetadataExcludesSecretsAndRedactsDescriptions() async throws {
        let spaceID = UUID()
        let store = MockAutofillKeychainStore()
        let vault = KeychainAutofillVault(store: store, servicePrefix: "test.ode")
        let pan = "4111111111111111"
        let cvc = "739"
        let descriptor = PaymentCardDescriptor(
            spaceID: spaceID,
            nickname: "Work Visa",
            cardholderName: "Ada Lovelace",
            brand: PaymentCardBrand.detect(cardNumber: pan),
            last4: "1111",
            expirationMonth: 12,
            expirationYear: 2029
        )
        let card = BrowserPaymentCard(descriptor: descriptor, cardNumber: pan, securityCode: cvc)

        XCTAssertFalse(card.description.contains(pan))
        XCTAssertFalse(card.description.contains(cvc))
        XCTAssertTrue(card.description.contains("<redacted>"))
        XCTAssertFalse(card.debugDescription.contains(pan))
        XCTAssertFalse(card.debugDescription.contains(cvc))

        try await vault.savePaymentCard(card, in: spaceID)
        let cardService = CredentialKeychainNamespace.paymentCardService(for: spaceID, prefix: "test.ode")
        let rawItems = await store.allItems(in: cardService)
        let stored = try XCTUnwrap(rawItems.first)
        let metadataJSON = String(decoding: stored.metadata, as: UTF8.self)
        XCTAssertFalse(metadataJSON.contains(pan), "PAN must never be stored in kSecAttrGeneric metadata.")
        XCTAssertFalse(metadataJSON.contains(cvc), "CVC must never be stored in kSecAttrGeneric metadata.")
        XCTAssertTrue(metadataJSON.contains("1111"))

        let loaded = try await vault.paymentCard(id: descriptor.id, in: spaceID)
        XCTAssertEqual(loaded, card)
    }

    func testBrandDetectionAndLuhnValidation() {
        XCTAssertEqual(PaymentCardBrand.detect(cardNumber: "4111 1111 1111 1111"), .visa)
        XCTAssertEqual(PaymentCardBrand.detect(cardNumber: "5555 5555 5555 4444"), .mastercard)
        XCTAssertEqual(PaymentCardBrand.detect(cardNumber: "2221 0000 0000 0009"), .mastercard)
        XCTAssertEqual(PaymentCardBrand.detect(cardNumber: "3782 8224 6310 005"), .americanExpress)
        XCTAssertEqual(PaymentCardBrand.detect(cardNumber: "6011 1111 1111 1117"), .discover)
        XCTAssertEqual(PaymentCardBrand.detect(cardNumber: "9999 0000 0000 0000"), .other)

        XCTAssertTrue(PaymentCardBrand.isValidLuhn("4111 1111 1111 1111"))
        XCTAssertTrue(PaymentCardBrand.isValidLuhn("378282246310005"))
        XCTAssertFalse(PaymentCardBrand.isValidLuhn("4111 1111 1111 1112"))
        XCTAssertFalse(PaymentCardBrand.isValidLuhn("1234"))
    }

    func testUnreadableItemResilienceAndSynchronizationRollback() async throws {
        let spaceID = UUID()
        let store = MockAutofillKeychainStore()
        let vault = KeychainAutofillVault(store: store, servicePrefix: "test.ode")

        let address = AutofillAddressDescriptor(
            spaceID: spaceID, label: "Home", fullName: "Ada Lovelace", streetLine1: "12 St James Sq", city: "London")
        let cardDescriptor = PaymentCardDescriptor(
            spaceID: spaceID, cardholderName: "Ada Lovelace", brand: .visa, last4: "1111",
            expirationMonth: 8, expirationYear: 2028)
        let card = BrowserPaymentCard(descriptor: cardDescriptor, cardNumber: "4111111111111111", securityCode: "123")

        try await vault.saveAddress(address, in: spaceID)
        try await vault.savePaymentCard(card, in: spaceID)

        // Inject a corrupt entry into the address service and verify inventory skips it cleanly.
        let addressService = CredentialKeychainNamespace.addressService(for: spaceID, prefix: "test.ode")
        await store.injectRaw(
            CredentialKeychainItem(
                account: "corrupt-id", metadata: Data("not-json".utf8), secret: Data(), isSynchronizable: false),
            in: addressService
        )
        let inventory = try await vault.addressInventory(in: spaceID)
        XCTAssertEqual(inventory.addresses, [address])
        XCTAssertEqual(inventory.unreadableCount, 1)

        // Fail migration on the card account and verify the address item rolls back to unsynchronized.
        await store.setFailingAccount(cardDescriptor.id.uuidString.lowercased())
        do {
            try await vault.setSynchronizable(true, in: spaceID)
            XCTFail("Expected synchronization migration to fail on card account")
        } catch {
            XCTAssertEqual(error as? MockAutofillKeychainError, .injectedFailure)
        }
        let addressesAfterRollback = try await vault.addresses(in: spaceID)
        XCTAssertEqual(addressesAfterRollback.first?.isSynchronizable, false)
    }

    func testSensitiveAccessRequiresTouchIDAndRevalidatesFillContextAndLeaseExpiry() async throws {
        let vault = InMemoryAutofillVault()
        let browser = BrowserStore(seed: .preview, autofillVault: vault)
        let space = try XCTUnwrap(browser.spaceModels.first)
        let assignment = BrowserSpaceRuntimeAssignment(space: space)
        let descriptor = PaymentCardDescriptor(
            spaceID: space.id, cardholderName: "Ada Lovelace", brand: .visa, last4: "1111",
            expirationMonth: 9, expirationYear: 2030)
        let card = BrowserPaymentCard(descriptor: descriptor, cardNumber: "4111111111111111", securityCode: "456")
        try await browser.savePaymentCard(card, in: space.id)

        let origin = try XCTUnwrap(CredentialOrigin(url: XCTUnwrap(URL(string: "https://shop.crest.test/checkout"))))
        var liveRequest: BrowserAutofillFillRequest? = BrowserAutofillFillRequest(
            kind: .paymentCard, origin: origin, topLevelOrigin: origin,
            requiresDeviceAuthentication: true, isCrossOriginFrame: false)

        // Denied authentication must refuse card access.
        let deniedAccess = BrowserAutofillSensitiveAccess(
            browser: browser, authenticator: MockAutofillAuthenticator(result: false))
        do {
            _ = try await deniedAccess.authorizePaymentCardFill(
                cardID: descriptor.id, matching: assignment, requestID: liveRequest!.id, expectedOrigin: origin,
                currentRequest: { liveRequest }, reason: "Test")
            XCTFail("Expected denied auth to throw")
        } catch {
            XCTAssertEqual(error as? BrowserAutofillSensitiveAccessError, .authenticationDenied)
        }

        // Changing the active request mid-authentication must refuse fill.
        let mutatingAuth = MockAutofillAuthenticator(result: true) {
            liveRequest = nil
        }
        let staleAccess = BrowserAutofillSensitiveAccess(browser: browser, authenticator: mutatingAuth)
        let staleRequest = try XCTUnwrap(liveRequest)
        do {
            _ = try await staleAccess.authorizePaymentCardFill(
                cardID: descriptor.id, matching: assignment, requestID: staleRequest.id, expectedOrigin: origin,
                currentRequest: { liveRequest }, reason: "Test")
            XCTFail("Expected stale request after auth to throw")
        } catch {
            XCTAssertEqual(error as? BrowserAutofillSensitiveAccessError, .staleOrMismatchedRequest)
        }

        // Successful auth returns card and reveal lease expires after 30s.
        liveRequest = staleRequest
        let okAccess = BrowserAutofillSensitiveAccess(
            browser: browser, authenticator: MockAutofillAuthenticator(result: true))
        let authorized = try await okAccess.authorizePaymentCardFill(
            cardID: descriptor.id, matching: assignment, requestID: staleRequest.id, expectedOrigin: origin,
            currentRequest: { liveRequest }, reason: "Test")
        XCTAssertEqual(authorized.descriptor.id, card.descriptor.id)
        XCTAssertEqual(authorized.descriptor.spaceID, card.descriptor.spaceID)
        XCTAssertEqual(authorized.descriptor.cardholderName, card.descriptor.cardholderName)
        XCTAssertEqual(authorized.descriptor.brand, card.descriptor.brand)
        XCTAssertEqual(authorized.descriptor.last4, card.descriptor.last4)
        XCTAssertEqual(authorized.descriptor.expirationMonth, card.descriptor.expirationMonth)
        XCTAssertEqual(authorized.descriptor.expirationYear, card.descriptor.expirationYear)
        XCTAssertEqual(authorized.cardNumber, card.cardNumber)
        XCTAssertEqual(authorized.securityCode, card.securityCode)

        let now = Date(timeIntervalSince1970: 1_000)
        let lease = BrowserAutofillSecretLease.reveal(card: authorized, issuedAt: now)
        XCTAssertEqual(lease.cardNumber(at: now.addingTimeInterval(29)), "4111111111111111")
        XCTAssertNil(lease.cardNumber(at: now.addingTimeInterval(31)))
        XCTAssertNil(lease.securityCode(at: now.addingTimeInterval(31)))
    }
}

private enum MockAutofillKeychainError: Error, Equatable {
    case injectedFailure
}

private actor MockAutofillKeychainStore: CredentialKeychainStoring {
    private var storage: [String: [String: CredentialKeychainItem]] = [:]
    private var failingAccount: String?

    func setFailingAccount(_ account: String?) {
        failingAccount = account
    }

    func injectRaw(_ item: CredentialKeychainItem, in service: String) {
        storage[service, default: [:]][item.account] = item
    }

    func allItems(in service: String) -> [CredentialKeychainItem] {
        Array(storage[service]?.values ?? [:].values)
    }

    func descriptorItems(in service: String) async throws -> [CredentialKeychainDescriptorItem] {
        allItems(in: service).map {
            CredentialKeychainDescriptorItem(
                account: $0.account, metadata: $0.metadata, isSynchronizable: $0.isSynchronizable)
        }
    }

    func items(in service: String) async throws -> [CredentialKeychainItem] {
        allItems(in: service)
    }

    func item(account: String, in service: String) async throws -> CredentialKeychainItem? {
        storage[service]?[account]
    }

    func upsert(_ item: CredentialKeychainItem, in service: String) async throws {
        if item.account == failingAccount {
            throw MockAutofillKeychainError.injectedFailure
        }
        storage[service, default: [:]][item.account] = item
    }

    func delete(account: String, in service: String) async throws {
        storage[service]?[account] = nil
    }

    func deleteAll(in service: String) async throws {
        storage[service] = nil
    }
}

private final class MockAutofillAuthenticator: BrowserDeviceAuthenticating {
    let result: Bool
    let onAuthenticate: (@MainActor @Sendable () -> Void)?

    init(result: Bool, onAuthenticate: (@MainActor @Sendable () -> Void)? = nil) {
        self.result = result
        self.onAuthenticate = onAuthenticate
    }

    func authenticate(reason: String) async throws -> Bool {
        await onAuthenticate?()
        return result
    }
}
