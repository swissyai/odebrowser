import Foundation
import Observation

// MARK: - Types

enum BrowserAutofillFillError: Error, Equatable, Sendable {
    case staleOrMismatchedRequest
    case autofillDisabled
    case formChanged
}

/// A page's address and payment card autofill session, shared across WebKit
/// and Chromium. Queries `OdeCore` (`AutofillOffer`) on every focus and fills
/// only the specific `BrowserContentFrame` and form that raised the request.
@Observable
@MainActor
final class BrowserAutofillSession {
    // MARK: - Types

    typealias FillTarget = (formID: String, frame: BrowserContentFrame)
    typealias Evaluate = @MainActor (String, [String: Any], BrowserContentFrame) async throws -> Any?

    // MARK: - Variables

    let spaceID: UUID
    private(set) var fillRequest: BrowserAutofillFillRequest?
    private(set) var isCredentialAccessEnabled: Bool
    private(set) var allowsAddresses: Bool
    private(set) var allowsPaymentCards: Bool

    @ObservationIgnored private let core: OdeCore
    @ObservationIgnored private let supportsAccess: Bool
    @ObservationIgnored private var isAllowedBySpace: @MainActor () -> Bool
    @ObservationIgnored private var spacePreferences: @MainActor () -> CredentialPreferences?
    @ObservationIgnored private var isSuppressedByExtension: @MainActor () -> Bool
    @ObservationIgnored private var fillTargets: [UUID: FillTarget] = [:]
    @ObservationIgnored private var fillFormID: String?

    var isAddressAutofillActive: Bool {
        guard supportsAccess, !isSuppressedByExtension(), isAllowedBySpace() else { return false }
        if let live = spacePreferences() {
            return live.isEnabled && live.autofillsAddresses
        }
        return isCredentialAccessEnabled && allowsAddresses
    }

    var isPaymentCardAutofillActive: Bool {
        guard supportsAccess, !isSuppressedByExtension(), isAllowedBySpace() else { return false }
        if let live = spacePreferences() {
            return live.isEnabled && live.autofillsPaymentCards
        }
        return isCredentialAccessEnabled && allowsPaymentCards
    }

    var isBridgeActive: Bool {
        isAddressAutofillActive || isPaymentCardAutofillActive
    }

    // MARK: - Initializers

    init(
        spaceID: UUID,
        core: OdeCore,
        supportsAccess: Bool,
        isCredentialAccessEnabled: Bool,
        allowsAddresses: Bool = true,
        allowsPaymentCards: Bool = true,
        isAllowedBySpace: @escaping @MainActor () -> Bool = { true },
        spacePreferences: @escaping @MainActor () -> CredentialPreferences? = { nil },
        isSuppressedByExtension: @escaping @MainActor () -> Bool = { false }
    ) {
        self.spaceID = spaceID
        self.core = core
        self.supportsAccess = supportsAccess
        self.isCredentialAccessEnabled = supportsAccess && isCredentialAccessEnabled
        self.allowsAddresses = supportsAccess && allowsAddresses
        self.allowsPaymentCards = supportsAccess && allowsPaymentCards
        self.isAllowedBySpace = isAllowedBySpace
        self.spacePreferences = spacePreferences
        self.isSuppressedByExtension = isSuppressedByExtension
    }

    // MARK: - Actions - Lifecycle

    func setPreferences(_ preferences: CredentialPreferences) {
        isCredentialAccessEnabled = supportsAccess && preferences.isEnabled
        allowsAddresses = supportsAccess && preferences.autofillsAddresses
        allowsPaymentCards = supportsAccess && preferences.autofillsPaymentCards
        reconcileActiveRequest()
    }

    func setCredentialAccessEnabled(_ isEnabled: Bool) {
        isCredentialAccessEnabled = supportsAccess && isEnabled
        reconcileActiveRequest()
    }

    func setSpaceAccessCheck(_ check: @escaping @MainActor () -> Bool) {
        isAllowedBySpace = check
        reconcileActiveRequest()
    }

    func dismissFillRequest() {
        fillFormID = nil
        guard let request = fillRequest else { return }
        fillTargets[request.id] = nil
        fillRequest = nil
    }

    func didStartNavigation() {
        dismissFillRequest()
    }

    func webContentProcessDidTerminate() {
        reset()
    }

    func reset() {
        dismissFillRequest()
        fillTargets.removeAll()
    }

    // MARK: - Actions - Messages

    func receive(_ body: Any, from frame: BrowserContentFrame, topLevelURL: URL?) {
        guard let message = BrowserAutofillFormMessage(body: body) else { return }
        if message.event == .dismiss {
            dismissFillRequest()
            return
        }
        guard
            let frameOrigin = CredentialOrigin(
                securityProtocol: frame.securityProtocol,
                host: frame.host,
                port: frame.port
            ),
            let topLevelURL,
            let topLevelOrigin = CredentialOrigin(url: topLevelURL)
        else { return }

        if message.event == .fieldGeometry {
            followField(message, frameOrigin: frameOrigin, isMainFrame: frame.isMainFrame)
            return
        }
        guard message.event == .focus,
            let kind = message.kind,
            let formID = message.formID
        else { return }

        guard isActive(for: kind) else {
            dismissFillRequest()
            return
        }
        let facts = AutofillFormFacts(
            kind: kind,
            frameOrigin: frameOrigin,
            topLevelOrigin: topLevelOrigin,
            isMainFrame: frame.isMainFrame,
            isTrusted: message.isTrustedUserEvent
        )
        guard let decision = try? core.query(AutofillOffer(facts: facts)), decision.allowed else {
            dismissFillRequest()
            return
        }

        let request = BrowserAutofillFillRequest(
            kind: kind,
            origin: frameOrigin,
            topLevelOrigin: topLevelOrigin,
            requiresDeviceAuthentication: decision.requiresDeviceAuthentication,
            isCrossOriginFrame: decision.isCrossOriginFrame,
            fieldRect: frame.isMainFrame ? message.fieldRect : nil
        )
        if let previous = fillRequest {
            fillTargets[previous.id] = nil
        }
        fillTargets[request.id] = (formID, frame)
        fillFormID = formID
        fillRequest = request
    }

    // MARK: - Actions - Filling

    func fillAddress(
        _ address: AutofillAddressDescriptor,
        for requestID: UUID,
        evaluate: Evaluate
    ) async throws {
        guard isAddressAutofillActive else {
            dismissFillRequest()
            throw BrowserAutofillFillError.autofillDisabled
        }
        guard let request = fillRequest,
            request.id == requestID,
            request.kind == .address,
            let target = fillTargets[requestID]
        else {
            throw BrowserAutofillFillError.staleOrMismatchedRequest
        }
        let payload: [String: String] = [
            "name": address.fullName,
            "given-name": address.givenName,
            "family-name": address.familyName,
            "street-address": address.fullStreetAddress,
            "address-line1": address.streetLine1,
            "address-line2": address.streetLine2,
            "address-level2": address.city,
            "address-level1": address.region,
            "postal-code": address.postalCode,
            "country": address.countryCode,
            "country-name": address.countryCode,
            "tel": address.phone,
            "email": address.email,
        ]
        let result = try await evaluate(
            "return globalThis.__crestAutofillBridge?.fillAddress(formID, payload) === true;",
            ["formID": target.formID, "payload": payload],
            target.frame
        )
        guard result as? Bool == true else {
            throw BrowserAutofillFillError.formChanged
        }
        dismissFillRequest()
    }

    func fillPaymentCard(
        _ card: BrowserPaymentCard,
        for requestID: UUID,
        evaluate: Evaluate
    ) async throws {
        guard isPaymentCardAutofillActive else {
            dismissFillRequest()
            throw BrowserAutofillFillError.autofillDisabled
        }
        guard let request = fillRequest,
            request.id == requestID,
            request.kind == .paymentCard,
            request.origin.isSecure,
            request.topLevelOrigin.isSecure,
            let target = fillTargets[requestID]
        else {
            throw BrowserAutofillFillError.staleOrMismatchedRequest
        }
        let payload: [String: String] = [
            "cardholderName": card.descriptor.cardholderName,
            "cardNumber": card.cardNumber,
            "securityCode": card.securityCode,
            "expirationMonth": card.descriptor.expirationMonthTwoDigit,
            "expirationYear2": card.descriptor.expirationYearTwoDigit,
            "expirationYear4": card.descriptor.expirationYearFourDigit,
        ]
        let result = try await evaluate(
            "return globalThis.__crestAutofillBridge?.fillPaymentCard(formID, payload) === true;",
            ["formID": target.formID, "payload": payload],
            target.frame
        )
        guard result as? Bool == true else {
            throw BrowserAutofillFillError.formChanged
        }
        dismissFillRequest()
    }

    // MARK: - Actions - Helpers

    private func isActive(for kind: AutofillKind) -> Bool {
        kind == .paymentCard ? isPaymentCardAutofillActive : isAddressAutofillActive
    }

    private func reconcileActiveRequest() {
        guard let request = fillRequest else { return }
        if !isActive(for: request.kind) {
            dismissFillRequest()
        }
    }

    private func followField(
        _ message: BrowserAutofillFormMessage,
        frameOrigin: CredentialOrigin,
        isMainFrame: Bool
    ) {
        guard isMainFrame,
            let request = fillRequest,
            request.fieldRect != nil,
            let formID = message.formID,
            formID == fillFormID,
            request.origin == frameOrigin,
            let fieldRect = message.fieldRect,
            fieldRect != request.fieldRect
        else { return }
        fillRequest = request.following(fieldRect)
    }
}
