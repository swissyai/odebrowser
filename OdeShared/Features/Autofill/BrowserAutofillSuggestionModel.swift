import Foundation
import Observation

/// Loads non-secret address or payment card suggestions for the active Space
/// without touching `kSecValueData`.
@Observable
@MainActor
final class BrowserAutofillSuggestionModel {
    // MARK: - Variables

    private(set) var isLoading = false
    private(set) var hasFailed = false
    private(set) var addresses: [AutofillAddressDescriptor] = []
    private(set) var paymentCards: [PaymentCardDescriptor] = []

    @ObservationIgnored private var activeRequestID: UUID?

    // MARK: - Actions - Loading

    func load(
        _ request: BrowserAutofillFillRequest,
        in spaceID: UUID,
        using browser: BrowserStore
    ) async {
        activeRequestID = request.id
        isLoading = true
        hasFailed = false
        addresses = []
        paymentCards = []
        defer {
            if activeRequestID == request.id {
                isLoading = false
            }
        }
        do {
            if request.kind == .paymentCard {
                let loaded = try await browser.savedPaymentCardDescriptors(in: spaceID)
                guard !Task.isCancelled, activeRequestID == request.id else { return }
                paymentCards = loaded
            } else {
                let loaded = try await browser.savedAddresses(in: spaceID)
                guard !Task.isCancelled, activeRequestID == request.id else { return }
                addresses = loaded
            }
        } catch {
            guard !Task.isCancelled, activeRequestID == request.id else { return }
            hasFailed = true
        }
    }

    func cancel() {
        activeRequestID = nil
        isLoading = false
    }
}
