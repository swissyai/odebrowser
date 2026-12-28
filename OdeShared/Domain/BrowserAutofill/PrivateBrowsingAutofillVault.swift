import Foundation

/// Autofill vault for Private Browsing Spaces: returns nothing and refuses saves.
struct PrivateBrowsingAutofillVault: AutofillVault {
    // MARK: - Actions - Addresses

    func addressInventory(in spaceID: UUID) async throws -> AutofillAddressInventory {
        AutofillAddressInventory(addresses: [], unreadableCount: 0)
    }

    func addresses(in spaceID: UUID) async throws -> [AutofillAddressDescriptor] { [] }

    func saveAddress(_ address: AutofillAddressDescriptor, in spaceID: UUID) async throws {
        throw AutofillVaultError.autofillDisabled
    }

    func deleteAddress(id: UUID, in spaceID: UUID) async throws {}

    // MARK: - Actions - Payment Cards

    func paymentCardInventory(in spaceID: UUID) async throws -> PaymentCardInventory {
        PaymentCardInventory(cards: [], unreadableCount: 0)
    }

    func paymentCardDescriptors(in spaceID: UUID) async throws -> [PaymentCardDescriptor] { [] }

    func paymentCard(id: UUID, in spaceID: UUID) async throws -> BrowserPaymentCard? { nil }

    func savePaymentCard(_ card: BrowserPaymentCard, in spaceID: UUID) async throws {
        throw AutofillVaultError.autofillDisabled
    }

    func deletePaymentCard(id: UUID, in spaceID: UUID) async throws {}

    // MARK: - Actions - Lifecycle

    func setSynchronizable(_ isSynchronizable: Bool, in spaceID: UUID) async throws {}
    func copyAll(from sourceSpaceID: UUID, to destinationSpaceID: UUID) async throws {}
    func deleteAll(in spaceID: UUID) async throws {}
    func deleteUnreadableItems(in spaceID: UUID) async throws {}
}
