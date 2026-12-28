import Foundation

/// What an in-page address or payment card autofill prompt asks of its page.
@MainActor
struct BrowserAutofillFillPort {
    // MARK: - Variables

    let spaceID: UUID
    let profileID: UUID
    let contentScale: CGFloat
    let currentRequest: @MainActor () -> BrowserAutofillFillRequest?
    let fillAddress: @MainActor (AutofillAddressDescriptor, UUID) async throws -> Void
    let fillPaymentCard: @MainActor (BrowserPaymentCard, UUID) async throws -> Void
    let dismiss: @MainActor () -> Void
}
