import Foundation

/// In-memory autofill vault for isolated launches, previews and tests.
/// Never touches the macOS or iOS Keychain.
actor InMemoryAutofillVault: AutofillVault {
    // MARK: - Variables

    private var addressesBySpace: [UUID: [UUID: AutofillAddressDescriptor]] = [:]
    private var cardsBySpace: [UUID: [UUID: BrowserPaymentCard]] = [:]

    // MARK: - Actions - Addresses

    func addressInventory(in spaceID: UUID) async throws -> AutofillAddressInventory {
        AutofillAddressInventory(addresses: try await addresses(in: spaceID), unreadableCount: 0)
    }

    func addresses(in spaceID: UUID) async throws -> [AutofillAddressDescriptor] {
        (addressesBySpace[spaceID]?.values.map { $0 } ?? []).sorted(by: Self.addressOrder)
    }

    func saveAddress(_ address: AutofillAddressDescriptor, in spaceID: UUID) async throws {
        guard address.spaceID == spaceID else {
            throw AutofillVaultError.spaceMismatch(expected: spaceID, actual: address.spaceID)
        }
        addressesBySpace[spaceID, default: [:]][address.id] = address
    }

    func deleteAddress(id: UUID, in spaceID: UUID) async throws {
        addressesBySpace[spaceID]?[id] = nil
    }

    // MARK: - Actions - Payment Cards

    func paymentCardInventory(in spaceID: UUID) async throws -> PaymentCardInventory {
        PaymentCardInventory(cards: try await paymentCardDescriptors(in: spaceID), unreadableCount: 0)
    }

    func paymentCardDescriptors(in spaceID: UUID) async throws -> [PaymentCardDescriptor] {
        (cardsBySpace[spaceID]?.values.map(\.descriptor) ?? []).sorted(by: Self.cardOrder)
    }

    func paymentCard(id: UUID, in spaceID: UUID) async throws -> BrowserPaymentCard? {
        cardsBySpace[spaceID]?[id]
    }

    func savePaymentCard(_ card: BrowserPaymentCard, in spaceID: UUID) async throws {
        guard card.descriptor.spaceID == spaceID else {
            throw AutofillVaultError.spaceMismatch(expected: spaceID, actual: card.descriptor.spaceID)
        }
        cardsBySpace[spaceID, default: [:]][card.descriptor.id] = card
    }

    func deletePaymentCard(id: UUID, in spaceID: UUID) async throws {
        cardsBySpace[spaceID]?[id] = nil
    }

    // MARK: - Actions - Lifecycle

    func setSynchronizable(_ isSynchronizable: Bool, in spaceID: UUID) async throws {
        if var addresses = addressesBySpace[spaceID] {
            for id in addresses.keys {
                addresses[id]?.isSynchronizable = isSynchronizable
            }
            addressesBySpace[spaceID] = addresses
        }
        if var cards = cardsBySpace[spaceID] {
            for (id, card) in cards {
                var descriptor = card.descriptor
                descriptor.isSynchronizable = isSynchronizable
                cards[id] = BrowserPaymentCard(
                    descriptor: descriptor, cardNumber: card.cardNumber, securityCode: card.securityCode)
            }
            cardsBySpace[spaceID] = cards
        }
    }

    func copyAll(from sourceSpaceID: UUID, to destinationSpaceID: UUID) async throws {
        guard sourceSpaceID != destinationSpaceID else { return }
        for address in addressesBySpace[sourceSpaceID]?.values ?? [:].values {
            let copied = address.copied(to: destinationSpaceID)
            addressesBySpace[destinationSpaceID, default: [:]][copied.id] = copied
        }
        for card in cardsBySpace[sourceSpaceID]?.values ?? [:].values {
            let copied = BrowserPaymentCard(
                descriptor: card.descriptor.copied(to: destinationSpaceID),
                cardNumber: card.cardNumber,
                securityCode: card.securityCode
            )
            cardsBySpace[destinationSpaceID, default: [:]][copied.descriptor.id] = copied
        }
    }

    func deleteAll(in spaceID: UUID) async throws {
        addressesBySpace[spaceID] = nil
        cardsBySpace[spaceID] = nil
    }

    func deleteUnreadableItems(in spaceID: UUID) async throws {}

    // MARK: - Actions - Ordering

    private static func addressOrder(_ lhs: AutofillAddressDescriptor, _ rhs: AutofillAddressDescriptor) -> Bool {
        let titleOrder = lhs.displayTitle.localizedCaseInsensitiveCompare(rhs.displayTitle)
        if titleOrder != .orderedSame { return titleOrder == .orderedAscending }
        return lhs.id.uuidString < rhs.id.uuidString
    }

    private static func cardOrder(_ lhs: PaymentCardDescriptor, _ rhs: PaymentCardDescriptor) -> Bool {
        let titleOrder = lhs.displayTitle.localizedCaseInsensitiveCompare(rhs.displayTitle)
        if titleOrder != .orderedSame { return titleOrder == .orderedAscending }
        return lhs.id.uuidString < rhs.id.uuidString
    }
}
