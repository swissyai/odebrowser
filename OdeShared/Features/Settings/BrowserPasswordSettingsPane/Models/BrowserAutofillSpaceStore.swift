import Foundation
import LocalAuthentication
import Observation

// MARK: - Types

struct BrowserAutofillAddressEditorRequest: Identifiable, Equatable {
    let id: UUID
    let spaceID: UUID
    let existing: AutofillAddressDescriptor?

    init(spaceID: UUID, existing: AutofillAddressDescriptor? = nil) {
        id = existing?.id ?? UUID()
        self.spaceID = spaceID
        self.existing = existing
    }
}

struct BrowserPaymentCardEditorRequest: Identifiable, Equatable {
    let id: UUID
    let spaceID: UUID
    let profileID: UUID
    let existing: BrowserPaymentCard?

    init(spaceID: UUID, profileID: UUID, existing: BrowserPaymentCard? = nil) {
        id = existing?.descriptor.id ?? UUID()
        self.spaceID = spaceID
        self.profileID = profileID
        self.existing = existing
    }
}

/// Manages saved addresses and payment cards for the currently selected Space
/// in Settings, enforcing Touch ID / device password verification before
/// opening, copying, or editing any payment card.
@Observable
@MainActor
final class BrowserAutofillSpaceStore {
    // MARK: - Variables

    private(set) var addresses: [AutofillAddressDescriptor] = []
    private(set) var paymentCards: [PaymentCardDescriptor] = []
    private(set) var isLoading = false
    private(set) var isAuthenticatingCard = false
    var errorMessage: String?
    var addressEditorRequest: BrowserAutofillAddressEditorRequest?
    var paymentCardEditorRequest: BrowserPaymentCardEditorRequest?

    @ObservationIgnored private let browser: BrowserStore

    var hasPendingOperation: Bool {
        isLoading || isAuthenticatingCard || addressEditorRequest != nil || paymentCardEditorRequest != nil
    }

    // MARK: - Initializers

    init(browser: BrowserStore) {
        self.browser = browser
    }

    // MARK: - Actions - Loading

    func load(in spaceID: UUID?, accessController: BrowserSpaceAccessController) async {
        isLoading = true
        defer { isLoading = false }
        guard let spaceID, unlockedSpace(spaceID, accessController: accessController) != nil else {
            clearSensitiveData()
            return
        }
        errorMessage = nil
        do {
            async let loadedAddresses = browser.savedAddressInventory(in: spaceID)
            async let loadedCards = browser.savedPaymentCardInventory(in: spaceID)
            let (addressInventory, cardInventory) = try await (loadedAddresses, loadedCards)
            guard !Task.isCancelled, unlockedSpace(spaceID, accessController: accessController) != nil else {
                clearSensitiveData()
                return
            }
            addresses = addressInventory.addresses
            paymentCards = cardInventory.cards
        } catch {
            guard !Task.isCancelled else { return }
            addresses = []
            paymentCards = []
            errorMessage = String(localized: "Ode couldn’t read this Space’s saved autofill details.")
        }
    }

    func clearSensitiveData() {
        addresses = []
        paymentCards = []
        errorMessage = nil
        addressEditorRequest = nil
        paymentCardEditorRequest = nil
    }

    // MARK: - Actions - Addresses

    func saveAddress(
        _ address: AutofillAddressDescriptor,
        reloading spaceID: UUID?,
        accessController: BrowserSpaceAccessController
    ) async -> Bool {
        guard let spaceID, unlockedSpace(spaceID, accessController: accessController) != nil else { return false }
        errorMessage = nil
        do {
            try await browser.saveAddress(address, in: spaceID)
            await load(in: spaceID, accessController: accessController)
            BrowserNoticeCenter.shared.post(
                BrowserNotice(message: String(localized: "Address Saved"), systemImage: "checkmark.circle.fill")
            )
            return true
        } catch {
            errorMessage = String(localized: "Ode couldn’t save that address in this Space.")
            return false
        }
    }

    func deleteAddress(
        _ address: AutofillAddressDescriptor,
        reloading spaceID: UUID?,
        accessController: BrowserSpaceAccessController
    ) {
        guard let spaceID, unlockedSpace(spaceID, accessController: accessController) != nil else { return }
        errorMessage = nil
        Task { @MainActor in
            do {
                try await browser.deleteAddress(id: address.id, in: spaceID)
                await load(in: spaceID, accessController: accessController)
            } catch {
                errorMessage = String(localized: "Ode couldn’t delete that address from this Space.")
            }
        }
    }

    // MARK: - Actions - Payment Cards

    func openPaymentCardEditor(
        for descriptor: PaymentCardDescriptor,
        in space: SpaceModel,
        accessController: BrowserSpaceAccessController
    ) {
        guard !isAuthenticatingCard, !accessController.isLocked(space) else { return }
        isAuthenticatingCard = true
        errorMessage = nil
        let assignment = BrowserSpaceRuntimeAssignment(space: space)
        let reason = String(localized: "Authenticate to view or edit \(descriptor.maskedSummary).")
        Task { @MainActor in
            defer { isAuthenticatingCard = false }
            do {
                let card = try await BrowserAutofillSensitiveAccess(browser: browser).revealPaymentCard(
                    id: descriptor.id,
                    matching: assignment,
                    reason: reason
                )
                guard browser.spaceModel(matching: assignment) != nil,
                    let currentSpace = browser.spaceModel(space.id),
                    !accessController.isLocked(currentSpace)
                else { return }
                paymentCardEditorRequest = BrowserPaymentCardEditorRequest(
                    spaceID: space.id, profileID: space.profileID, existing: card
                )
            } catch BrowserAutofillSensitiveAccessError.authenticationDenied {
                return
            } catch let error as LAError where Self.isUserCancellation(error) {
                return
            } catch {
                errorMessage = String(localized: "Ode couldn’t authenticate and read that payment card.")
            }
        }
    }

    func savePaymentCard(
        _ card: BrowserPaymentCard,
        reloading spaceID: UUID?,
        accessController: BrowserSpaceAccessController
    ) async -> Bool {
        guard let spaceID, unlockedSpace(spaceID, accessController: accessController) != nil else { return false }
        errorMessage = nil
        do {
            try await browser.savePaymentCard(card, in: spaceID)
            await load(in: spaceID, accessController: accessController)
            BrowserNoticeCenter.shared.post(
                BrowserNotice(message: String(localized: "Payment Card Saved"), systemImage: "checkmark.circle.fill")
            )
            return true
        } catch {
            errorMessage = String(localized: "Ode couldn’t save that payment card in this Space.")
            return false
        }
    }

    func deletePaymentCard(
        _ card: PaymentCardDescriptor,
        reloading spaceID: UUID?,
        accessController: BrowserSpaceAccessController
    ) {
        guard let spaceID, unlockedSpace(spaceID, accessController: accessController) != nil else { return }
        errorMessage = nil
        Task { @MainActor in
            do {
                try await browser.deletePaymentCard(id: card.id, in: spaceID)
                await load(in: spaceID, accessController: accessController)
            } catch {
                errorMessage = String(localized: "Ode couldn’t delete that payment card from this Space.")
            }
        }
    }

    // MARK: - Actions - Helpers

    private func unlockedSpace(_ spaceID: UUID, accessController: BrowserSpaceAccessController) -> SpaceModel? {
        guard let space = browser.spaceModel(spaceID), !accessController.isLocked(space) else { return nil }
        return space
    }

    private static func isUserCancellation(_ error: LAError) -> Bool {
        switch error.code {
        case .userCancel, .appCancel, .systemCancel: true
        default: false
        }
    }
}
