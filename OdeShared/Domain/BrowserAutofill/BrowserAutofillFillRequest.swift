import Foundation

/// An active address or payment card autofill suggestion prompt for a focused
/// form field in one frame.
struct BrowserAutofillFillRequest: Identifiable, Equatable, Sendable {
    // MARK: - Variables

    let id: UUID
    let kind: AutofillKind
    let origin: CredentialOrigin
    let topLevelOrigin: CredentialOrigin
    let requiresDeviceAuthentication: Bool
    let isCrossOriginFrame: Bool
    let requestedAt: Date
    let fieldRect: BrowserCredentialFieldRect?

    // MARK: - Initializers

    init(
        id: UUID = UUID(),
        kind: AutofillKind,
        origin: CredentialOrigin,
        topLevelOrigin: CredentialOrigin,
        requiresDeviceAuthentication: Bool,
        isCrossOriginFrame: Bool,
        requestedAt: Date = .now,
        fieldRect: BrowserCredentialFieldRect? = nil
    ) {
        self.id = id
        self.kind = kind
        self.origin = origin
        self.topLevelOrigin = topLevelOrigin
        self.requiresDeviceAuthentication = requiresDeviceAuthentication
        self.isCrossOriginFrame = isCrossOriginFrame
        self.requestedAt = requestedAt
        self.fieldRect = fieldRect
    }

    // MARK: - Actions - Geometry

    func following(_ fieldRect: BrowserCredentialFieldRect) -> Self {
        Self(
            id: id,
            kind: kind,
            origin: origin,
            topLevelOrigin: topLevelOrigin,
            requiresDeviceAuthentication: requiresDeviceAuthentication,
            isCrossOriginFrame: isCrossOriginFrame,
            requestedAt: requestedAt,
            fieldRect: fieldRect
        )
    }
}
