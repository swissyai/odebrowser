import Foundation

// MARK: - Actions - Autofill

extension BrowserStore {
    func savedAddresses(in spaceID: UUID) async throws -> [AutofillAddressDescriptor] {
        guard spaceModel(spaceID) != nil else { throw AutofillVaultError.missingSpace }
        var result: [AutofillAddressDescriptor] = []
        for vault in credentialSpaceIDs(of: spaceID) {
            result += try await autofillVault.addresses(in: vault)
        }
        return result
    }

    func savedAddressInventory(in spaceID: UUID) async throws -> AutofillAddressInventory {
        guard spaceModel(spaceID) != nil else { throw AutofillVaultError.missingSpace }
        var addresses: [AutofillAddressDescriptor] = []
        var unreadableCount = 0
        for vault in credentialSpaceIDs(of: spaceID) {
            let inventory = try await autofillVault.addressInventory(in: vault)
            addresses += inventory.addresses
            unreadableCount += inventory.unreadableCount
        }
        return AutofillAddressInventory(addresses: addresses, unreadableCount: unreadableCount)
    }

    func savedPaymentCardDescriptors(in spaceID: UUID) async throws -> [PaymentCardDescriptor] {
        guard spaceModel(spaceID) != nil else { throw AutofillVaultError.missingSpace }
        var result: [PaymentCardDescriptor] = []
        for vault in credentialSpaceIDs(of: spaceID) {
            result += try await autofillVault.paymentCardDescriptors(in: vault)
        }
        return result
    }

    func savedPaymentCardInventory(in spaceID: UUID) async throws -> PaymentCardInventory {
        guard spaceModel(spaceID) != nil else { throw AutofillVaultError.missingSpace }
        var cards: [PaymentCardDescriptor] = []
        var unreadableCount = 0
        for vault in credentialSpaceIDs(of: spaceID) {
            let inventory = try await autofillVault.paymentCardInventory(in: vault)
            cards += inventory.cards
            unreadableCount += inventory.unreadableCount
        }
        return PaymentCardInventory(cards: cards, unreadableCount: unreadableCount)
    }

    func paymentCard(id: UUID, in spaceID: UUID) async throws -> BrowserPaymentCard? {
        guard spaceModel(spaceID) != nil else { throw AutofillVaultError.missingSpace }
        for vault in credentialSpaceIDs(of: spaceID) {
            if let card = try await autofillVault.paymentCard(id: id, in: vault) {
                return card
            }
        }
        return nil
    }

    func saveAddress(_ address: AutofillAddressDescriptor, in spaceID: UUID) async throws {
        guard let space = spaceModel(spaceID) else { throw AutofillVaultError.missingSpace }
        let vaults = credentialSpaceIDs(of: spaceID)
        let targetVault = vaults.contains(address.spaceID) ? address.spaceID : vaults[0]
        var normalized = address.copied(to: targetVault)
        normalized.isSynchronizable = space.settings.credentialPreferences.syncsOdePasswordsWithICloud
        normalized.updatedAt = .now
        try await autofillVault.saveAddress(normalized, in: targetVault)
    }

    func deleteAddress(id: UUID, in spaceID: UUID) async throws {
        guard spaceModel(spaceID) != nil else { throw AutofillVaultError.missingSpace }
        for vault in credentialSpaceIDs(of: spaceID) {
            try await autofillVault.deleteAddress(id: id, in: vault)
        }
    }

    func savePaymentCard(_ card: BrowserPaymentCard, in spaceID: UUID) async throws {
        guard let space = spaceModel(spaceID) else { throw AutofillVaultError.missingSpace }
        let vaults = credentialSpaceIDs(of: spaceID)
        let targetVault = vaults.contains(card.descriptor.spaceID) ? card.descriptor.spaceID : vaults[0]
        var descriptor = card.descriptor.copied(to: targetVault)
        descriptor.isSynchronizable = space.settings.credentialPreferences.syncsOdePasswordsWithICloud
        descriptor.updatedAt = .now
        let normalized = BrowserPaymentCard(
            descriptor: descriptor,
            cardNumber: card.cardNumber,
            securityCode: card.securityCode
        )
        try await autofillVault.savePaymentCard(normalized, in: targetVault)
    }

    func deletePaymentCard(id: UUID, in spaceID: UUID) async throws {
        guard spaceModel(spaceID) != nil else { throw AutofillVaultError.missingSpace }
        for vault in credentialSpaceIDs(of: spaceID) {
            try await autofillVault.deletePaymentCard(id: id, in: vault)
        }
    }
}
