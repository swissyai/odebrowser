import Foundation

/// Encodes and decodes per-Space address and payment card Keychain items.
/// Payment card non-secret metadata goes into `kSecAttrGeneric`; PAN and CVC
/// are encoded only here into `kSecValueData`.
struct AutofillKeychainCodec: Sendable {
    // MARK: - Types

    private struct PaymentCardSecretPayload: Codable {
        let cardNumber: String
        let securityCode: String
    }

    // MARK: - Variables

    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return encoder
    }()
    private let decoder = JSONDecoder()

    // MARK: - Actions - Addresses

    func addressItem(
        for address: AutofillAddressDescriptor,
        expectedSpaceID: UUID
    ) throws -> CredentialKeychainItem {
        guard address.spaceID == expectedSpaceID else {
            throw AutofillVaultError.spaceMismatch(expected: expectedSpaceID, actual: address.spaceID)
        }
        let item = CredentialKeychainItem(
            account: account(for: address.id),
            metadata: try encoder.encode(address),
            secret: Data(),
            isSynchronizable: address.isSynchronizable
        )
        _ = try addressDescriptor(from: item, expectedSpaceID: expectedSpaceID)
        return item
    }

    func addressDescriptor(
        from item: CredentialKeychainDescriptorItem,
        expectedSpaceID: UUID
    ) throws -> AutofillAddressDescriptor {
        try decodeAddress(
            account: item.account,
            metadata: item.metadata,
            isSynchronizable: item.isSynchronizable,
            expectedSpaceID: expectedSpaceID
        )
    }

    func addressDescriptor(
        from item: CredentialKeychainItem,
        expectedSpaceID: UUID
    ) throws -> AutofillAddressDescriptor {
        try decodeAddress(
            account: item.account,
            metadata: item.metadata,
            isSynchronizable: item.isSynchronizable,
            expectedSpaceID: expectedSpaceID
        )
    }

    func migratedAddressItem(
        from item: CredentialKeychainItem,
        isSynchronizable: Bool,
        expectedSpaceID: UUID
    ) throws -> CredentialKeychainItem {
        var descriptor = try addressDescriptor(from: item, expectedSpaceID: expectedSpaceID)
        descriptor.isSynchronizable = isSynchronizable
        return CredentialKeychainItem(
            account: item.account,
            metadata: try encoder.encode(descriptor),
            secret: item.secret,
            isSynchronizable: isSynchronizable
        )
    }

    // MARK: - Actions - Payment Cards

    func paymentCardItem(
        for card: BrowserPaymentCard,
        expectedSpaceID: UUID
    ) throws -> CredentialKeychainItem {
        guard card.descriptor.spaceID == expectedSpaceID else {
            throw AutofillVaultError.spaceMismatch(expected: expectedSpaceID, actual: card.descriptor.spaceID)
        }
        let digits = PaymentCardBrand.digitsOnly(card.cardNumber)
        guard (12...19).contains(digits.count),
            String(digits.suffix(4)) == card.descriptor.last4,
            (1...12).contains(card.descriptor.expirationMonth),
            (2000...2150).contains(card.descriptor.expirationYear)
        else {
            throw AutofillVaultError.invalidPaymentCard
        }
        let secretPayload = PaymentCardSecretPayload(
            cardNumber: digits,
            securityCode: PaymentCardBrand.digitsOnly(card.securityCode)
        )
        let item = CredentialKeychainItem(
            account: account(for: card.descriptor.id),
            metadata: try encoder.encode(card.descriptor),
            secret: try encoder.encode(secretPayload),
            isSynchronizable: card.descriptor.isSynchronizable
        )
        _ = try paymentCard(from: item, expectedID: card.descriptor.id, expectedSpaceID: expectedSpaceID)
        return item
    }

    func paymentCardDescriptor(
        from item: CredentialKeychainDescriptorItem,
        expectedSpaceID: UUID
    ) throws -> PaymentCardDescriptor {
        try decodePaymentCardDescriptor(
            account: item.account,
            metadata: item.metadata,
            isSynchronizable: item.isSynchronizable,
            expectedSpaceID: expectedSpaceID
        )
    }

    func paymentCardDescriptor(
        from item: CredentialKeychainItem,
        expectedSpaceID: UUID
    ) throws -> PaymentCardDescriptor {
        try decodePaymentCardDescriptor(
            account: item.account,
            metadata: item.metadata,
            isSynchronizable: item.isSynchronizable,
            expectedSpaceID: expectedSpaceID
        )
    }

    func paymentCard(
        from item: CredentialKeychainItem,
        expectedID: UUID,
        expectedSpaceID: UUID
    ) throws -> BrowserPaymentCard {
        let descriptor = try paymentCardDescriptor(from: item, expectedSpaceID: expectedSpaceID)
        guard descriptor.id == expectedID,
            let payload = try? decoder.decode(PaymentCardSecretPayload.self, from: item.secret)
        else {
            throw AutofillVaultError.malformedStoredItem
        }
        let digits = PaymentCardBrand.digitsOnly(payload.cardNumber)
        guard (12...19).contains(digits.count), String(digits.suffix(4)) == descriptor.last4 else {
            throw AutofillVaultError.malformedStoredItem
        }
        return BrowserPaymentCard(
            descriptor: descriptor,
            cardNumber: digits,
            securityCode: PaymentCardBrand.digitsOnly(payload.securityCode)
        )
    }

    func migratedPaymentCardItem(
        from item: CredentialKeychainItem,
        isSynchronizable: Bool,
        expectedSpaceID: UUID
    ) throws -> CredentialKeychainItem {
        var descriptor = try paymentCardDescriptor(from: item, expectedSpaceID: expectedSpaceID)
        descriptor.isSynchronizable = isSynchronizable
        return CredentialKeychainItem(
            account: item.account,
            metadata: try encoder.encode(descriptor),
            secret: item.secret,
            isSynchronizable: isSynchronizable
        )
    }

    // MARK: - Actions - Decoding

    private func decodeAddress(
        account: String,
        metadata: Data,
        isSynchronizable: Bool,
        expectedSpaceID: UUID
    ) throws -> AutofillAddressDescriptor {
        guard let descriptor = try? decoder.decode(AutofillAddressDescriptor.self, from: metadata),
            descriptor.spaceID == expectedSpaceID,
            self.account(for: descriptor.id) == account,
            descriptor.isSynchronizable == isSynchronizable
        else {
            throw AutofillVaultError.malformedStoredItem
        }
        return descriptor
    }

    private func decodePaymentCardDescriptor(
        account: String,
        metadata: Data,
        isSynchronizable: Bool,
        expectedSpaceID: UUID
    ) throws -> PaymentCardDescriptor {
        guard let descriptor = try? decoder.decode(PaymentCardDescriptor.self, from: metadata),
            descriptor.spaceID == expectedSpaceID,
            self.account(for: descriptor.id) == account,
            descriptor.isSynchronizable == isSynchronizable,
            (1...12).contains(descriptor.expirationMonth),
            (2000...2150).contains(descriptor.expirationYear),
            descriptor.last4.count == 4,
            descriptor.last4.allSatisfy({ $0.isASCII && $0.isNumber })
        else {
            throw AutofillVaultError.malformedStoredItem
        }
        return descriptor
    }

    private func account(for id: UUID) -> String {
        id.uuidString.lowercased()
    }
}
