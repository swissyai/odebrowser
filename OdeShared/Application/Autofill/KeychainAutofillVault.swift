import Foundation

/// Per-Space Data Protection Keychain vault for saved addresses and payment
/// cards. Mirrors `KeychainCredentialVault` with a serialized write queue,
/// unreadable-item resilience, and rollback-safe synchronization migration.
actor KeychainAutofillVault: AutofillVault {
    // MARK: - Variables

    private let store: any CredentialKeychainStoring
    private let servicePrefix: String
    private let codec = AutofillKeychainCodec()
    private var isWriting = false
    private var waitingWrites: [CheckedContinuation<Void, Never>] = []

    // MARK: - Initializers

    init(
        store: any CredentialKeychainStoring = SecurityCredentialKeychainStore(),
        servicePrefix: String = CredentialKeychainNamespace.productionPrefix
    ) {
        self.store = store
        self.servicePrefix = servicePrefix
    }

    // MARK: - Actions - Addresses

    func addressInventory(in spaceID: UUID) async throws -> AutofillAddressInventory {
        let items = try await store.descriptorItems(in: addressService(for: spaceID))
        let descriptors = items.compactMap { try? codec.addressDescriptor(from: $0, expectedSpaceID: spaceID) }
        return AutofillAddressInventory(
            addresses: descriptors.sorted(by: Self.addressOrder),
            unreadableCount: items.count - descriptors.count
        )
    }

    func addresses(in spaceID: UUID) async throws -> [AutofillAddressDescriptor] {
        try await addressInventory(in: spaceID).addresses
    }

    func saveAddress(_ address: AutofillAddressDescriptor, in spaceID: UUID) async throws {
        let item = try codec.addressItem(for: address, expectedSpaceID: spaceID)
        try await writing {
            try await store.upsert(item, in: addressService(for: spaceID))
        }
    }

    func deleteAddress(id: UUID, in spaceID: UUID) async throws {
        try await writing {
            try await store.delete(account: id.uuidString.lowercased(), in: addressService(for: spaceID))
        }
    }

    // MARK: - Actions - Payment Cards

    func paymentCardInventory(in spaceID: UUID) async throws -> PaymentCardInventory {
        let items = try await store.descriptorItems(in: paymentCardService(for: spaceID))
        let descriptors = items.compactMap { try? codec.paymentCardDescriptor(from: $0, expectedSpaceID: spaceID) }
        return PaymentCardInventory(
            cards: descriptors.sorted(by: Self.cardOrder),
            unreadableCount: items.count - descriptors.count
        )
    }

    func paymentCardDescriptors(in spaceID: UUID) async throws -> [PaymentCardDescriptor] {
        try await paymentCardInventory(in: spaceID).cards
    }

    func paymentCard(id: UUID, in spaceID: UUID) async throws -> BrowserPaymentCard? {
        let account = id.uuidString.lowercased()
        guard let item = try await store.item(account: account, in: paymentCardService(for: spaceID)) else {
            return nil
        }
        return try codec.paymentCard(from: item, expectedID: id, expectedSpaceID: spaceID)
    }

    func savePaymentCard(_ card: BrowserPaymentCard, in spaceID: UUID) async throws {
        let item = try codec.paymentCardItem(for: card, expectedSpaceID: spaceID)
        try await writing {
            try await store.upsert(item, in: paymentCardService(for: spaceID))
        }
    }

    func deletePaymentCard(id: UUID, in spaceID: UUID) async throws {
        try await writing {
            try await store.delete(account: id.uuidString.lowercased(), in: paymentCardService(for: spaceID))
        }
    }

    // MARK: - Actions - Lifecycle

    func setSynchronizable(_ isSynchronizable: Bool, in spaceID: UUID) async throws {
        try await writing {
            var migrated: [(service: String, original: CredentialKeychainItem)] = []
            do {
                try await migrateService(
                    addressService(for: spaceID),
                    isSynchronizable: isSynchronizable,
                    migrated: &migrated
                ) { item in
                    guard (try? codec.addressDescriptor(from: item, expectedSpaceID: spaceID)) != nil else {
                        return nil
                    }
                    return try codec.migratedAddressItem(
                        from: item, isSynchronizable: isSynchronizable, expectedSpaceID: spaceID)
                }
                try await migrateService(
                    paymentCardService(for: spaceID),
                    isSynchronizable: isSynchronizable,
                    migrated: &migrated
                ) { item in
                    guard (try? codec.paymentCardDescriptor(from: item, expectedSpaceID: spaceID)) != nil else {
                        return nil
                    }
                    return try codec.migratedPaymentCardItem(
                        from: item, isSynchronizable: isSynchronizable, expectedSpaceID: spaceID)
                }
            } catch {
                for entry in migrated.reversed() {
                    try? await store.upsert(entry.original, in: entry.service)
                }
                throw error
            }
        }
    }

    func copyAll(from sourceSpaceID: UUID, to destinationSpaceID: UUID) async throws {
        guard sourceSpaceID != destinationSpaceID else { return }
        let sourceAddresses = try await addresses(in: sourceSpaceID)
        let sourceCardDescriptors = try await paymentCardDescriptors(in: sourceSpaceID)
        var sourceCards: [BrowserPaymentCard] = []
        for descriptor in sourceCardDescriptors {
            if let card = try? await paymentCard(id: descriptor.id, in: sourceSpaceID) {
                sourceCards.append(card)
            }
        }
        try await writing {
            let destinationAddresses = addressService(for: destinationSpaceID)
            for address in sourceAddresses {
                let item = try codec.addressItem(
                    for: address.copied(to: destinationSpaceID), expectedSpaceID: destinationSpaceID)
                try await store.upsert(item, in: destinationAddresses)
            }
            let destinationCards = paymentCardService(for: destinationSpaceID)
            for card in sourceCards {
                let copied = BrowserPaymentCard(
                    descriptor: card.descriptor.copied(to: destinationSpaceID),
                    cardNumber: card.cardNumber,
                    securityCode: card.securityCode
                )
                let item = try codec.paymentCardItem(for: copied, expectedSpaceID: destinationSpaceID)
                try await store.upsert(item, in: destinationCards)
            }
        }
    }

    func deleteAll(in spaceID: UUID) async throws {
        try await writing {
            try await store.deleteAll(in: addressService(for: spaceID))
            try await store.deleteAll(in: paymentCardService(for: spaceID))
        }
    }

    func deleteUnreadableItems(in spaceID: UUID) async throws {
        try await writing {
            let addresses = addressService(for: spaceID)
            for item in try await store.descriptorItems(in: addresses)
            where (try? codec.addressDescriptor(from: item, expectedSpaceID: spaceID)) == nil {
                try await store.delete(account: item.account, in: addresses)
            }
            let cards = paymentCardService(for: spaceID)
            for item in try await store.descriptorItems(in: cards)
            where (try? codec.paymentCardDescriptor(from: item, expectedSpaceID: spaceID)) == nil {
                try await store.delete(account: item.account, in: cards)
            }
        }
    }

    // MARK: - Actions - Turns

    private func writing<Result>(_ write: () async throws -> Result) async rethrows -> Result {
        if isWriting {
            await withCheckedContinuation { waitingWrites.append($0) }
        } else {
            isWriting = true
        }
        defer {
            if waitingWrites.isEmpty {
                isWriting = false
            } else {
                waitingWrites.removeFirst().resume()
            }
        }
        return try await write()
    }

    private func migrateService(
        _ service: String,
        isSynchronizable: Bool,
        migrated: inout [(service: String, original: CredentialKeychainItem)],
        transform: (CredentialKeychainItem) throws -> CredentialKeychainItem?
    ) async throws {
        let originalItems = try await store.items(in: service)
        for item in originalItems where item.isSynchronizable != isSynchronizable {
            guard let updated = try transform(item) else { continue }
            try await store.upsert(updated, in: service)
            migrated.append((service, item))
        }
    }

    private func addressService(for spaceID: UUID) -> String {
        CredentialKeychainNamespace.addressService(for: spaceID, prefix: servicePrefix)
    }

    private func paymentCardService(for spaceID: UUID) -> String {
        CredentialKeychainNamespace.paymentCardService(for: spaceID, prefix: servicePrefix)
    }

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
