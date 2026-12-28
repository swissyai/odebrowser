import Foundation

// MARK: - Types

enum BrowserAutofillSensitiveAccessError: Error, Equatable, Sendable {
    case authenticationDenied
    case missingCard
    case staleOrMismatchedRequest
}

/// Time-limited lease for revealing or copying a payment card secret.
/// Never logs or encodes the secret value.
struct BrowserAutofillSecretLease: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    // MARK: - Static Variables

    static let revealLifetime: TimeInterval = 30
    static let clipboardLifetime: TimeInterval = 60

    // MARK: - Variables

    let expiration: Date
    private let cardNumber: String
    private let securityCode: String

    var description: String { "BrowserAutofillSecretLease(expiration: \(expiration), secret: <redacted>)" }
    var debugDescription: String { description }

    // MARK: - Initializers

    private init(cardNumber: String, securityCode: String, expiration: Date) {
        self.cardNumber = cardNumber
        self.securityCode = securityCode
        self.expiration = expiration
    }

    // MARK: - Actions - Leases

    static func reveal(card: BrowserPaymentCard, issuedAt: Date = .now) -> Self {
        Self(
            cardNumber: card.cardNumber,
            securityCode: card.securityCode,
            expiration: issuedAt.addingTimeInterval(revealLifetime)
        )
    }

    static func clipboard(secret: String, issuedAt: Date = .now) -> BrowserCredentialSecretLease {
        BrowserCredentialSecretLease.clipboard(password: secret, issuedAt: issuedAt)
    }

    func cardNumber(at date: Date = .now) -> String? {
        date < expiration ? cardNumber : nil
    }

    func securityCode(at date: Date = .now) -> String? {
        date < expiration ? securityCode : nil
    }
}

/// Gates every payment card fill, reveal, copy and edit behind Touch ID or
/// device owner authentication, reading `kSecValueData` only after verification
/// succeeds and re-validating Space ownership and fill origin afterwards.
@MainActor
final class BrowserAutofillSensitiveAccess {
    // MARK: - Variables

    private let browser: BrowserStore
    private let authenticator: any BrowserDeviceAuthenticating

    // MARK: - Initializers

    init(
        browser: BrowserStore,
        authenticator: any BrowserDeviceAuthenticating = SystemBrowserDeviceAuthenticator()
    ) {
        self.browser = browser
        self.authenticator = authenticator
    }

    // MARK: - Actions - Access

    func revealPaymentCard(
        id: UUID,
        matching assignment: BrowserSpaceRuntimeAssignment,
        reason: String = String(localized: "Authenticate to view this Ode payment card.")
    ) async throws -> BrowserPaymentCard {
        guard browser.spaceModel(matching: assignment) != nil else {
            throw BrowserAutofillSensitiveAccessError.missingCard
        }
        guard try await authenticator.authenticate(reason: reason) else {
            throw BrowserAutofillSensitiveAccessError.authenticationDenied
        }
        guard browser.spaceModel(matching: assignment) != nil else {
            throw BrowserAutofillSensitiveAccessError.missingCard
        }
        guard let card = try await browser.paymentCard(id: id, in: assignment.spaceID),
            browser.spaceModel(matching: assignment) != nil,
            card.descriptor.id == id,
            browser.credentialSpaceIDs(of: assignment.spaceID).contains(card.descriptor.spaceID)
        else {
            throw BrowserAutofillSensitiveAccessError.missingCard
        }
        return card
    }

    func authorizePaymentCardFill(
        cardID: UUID,
        matching assignment: BrowserSpaceRuntimeAssignment,
        requestID: UUID,
        expectedOrigin: CredentialOrigin,
        currentRequest: @MainActor () -> BrowserAutofillFillRequest?,
        reason: String
    ) async throws -> BrowserPaymentCard {
        guard
            isFillStillValid(
                assignment: assignment, requestID: requestID, expectedOrigin: expectedOrigin,
                currentRequest: currentRequest)
        else {
            throw BrowserAutofillSensitiveAccessError.staleOrMismatchedRequest
        }
        guard try await authenticator.authenticate(reason: reason) else {
            throw BrowserAutofillSensitiveAccessError.authenticationDenied
        }
        guard
            isFillStillValid(
                assignment: assignment, requestID: requestID, expectedOrigin: expectedOrigin,
                currentRequest: currentRequest)
        else {
            throw BrowserAutofillSensitiveAccessError.staleOrMismatchedRequest
        }
        guard let card = try await browser.paymentCard(id: cardID, in: assignment.spaceID),
            card.descriptor.id == cardID,
            browser.credentialSpaceIDs(of: assignment.spaceID).contains(card.descriptor.spaceID)
        else {
            throw BrowserAutofillSensitiveAccessError.missingCard
        }
        guard
            isFillStillValid(
                assignment: assignment, requestID: requestID, expectedOrigin: expectedOrigin,
                currentRequest: currentRequest)
        else {
            throw BrowserAutofillSensitiveAccessError.staleOrMismatchedRequest
        }
        return card
    }

    private func isFillStillValid(
        assignment: BrowserSpaceRuntimeAssignment,
        requestID: UUID,
        expectedOrigin: CredentialOrigin,
        currentRequest: @MainActor () -> BrowserAutofillFillRequest?
    ) -> Bool {
        guard let space = browser.spaceModel(matching: assignment),
            space.settings.credentialPreferences.isEnabled,
            space.settings.credentialPreferences.autofillsPaymentCards,
            let request = currentRequest(),
            request.id == requestID,
            request.kind == .paymentCard,
            request.origin == expectedOrigin,
            request.origin.isSecure,
            request.topLevelOrigin.isSecure
        else {
            return false
        }
        return true
    }
}
