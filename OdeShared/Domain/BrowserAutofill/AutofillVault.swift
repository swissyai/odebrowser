import Foundation

// MARK: - Types

struct AutofillAddressInventory: Equatable, Sendable {
    let addresses: [AutofillAddressDescriptor]
    let unreadableCount: Int
}

struct PaymentCardInventory: Equatable, Sendable {
    let cards: [PaymentCardDescriptor]
    let unreadableCount: Int
}

enum AutofillVaultError: Error, Equatable, Sendable {
    case spaceMismatch(expected: UUID, actual: UUID)
    case malformedStoredItem
    case invalidPaymentCard
    case missingSpace
    case autofillDisabled
}

protocol AutofillVault: Sendable {
    func addressInventory(in spaceID: UUID) async throws -> AutofillAddressInventory
    func addresses(in spaceID: UUID) async throws -> [AutofillAddressDescriptor]
    func saveAddress(_ address: AutofillAddressDescriptor, in spaceID: UUID) async throws
    func deleteAddress(id: UUID, in spaceID: UUID) async throws

    func paymentCardInventory(in spaceID: UUID) async throws -> PaymentCardInventory
    func paymentCardDescriptors(in spaceID: UUID) async throws -> [PaymentCardDescriptor]
    func paymentCard(id: UUID, in spaceID: UUID) async throws -> BrowserPaymentCard?
    func savePaymentCard(_ card: BrowserPaymentCard, in spaceID: UUID) async throws
    func deletePaymentCard(id: UUID, in spaceID: UUID) async throws

    func setSynchronizable(_ isSynchronizable: Bool, in spaceID: UUID) async throws
    func copyAll(from sourceSpaceID: UUID, to destinationSpaceID: UUID) async throws
    func deleteAll(in spaceID: UUID) async throws
    func deleteUnreadableItems(in spaceID: UUID) async throws
}
