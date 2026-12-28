import Foundation

/// Non-secret metadata for a saved payment card in one Space. Stored in
/// `kSecAttrGeneric` so Ode can list and offer cards without reading the
/// encrypted card number or security code from `kSecValueData`.
struct PaymentCardDescriptor: Identifiable, Codable, Equatable, Sendable {
    // MARK: - Variables

    let id: UUID
    let spaceID: UUID
    var nickname: String
    var cardholderName: String
    var brand: PaymentCardBrand
    var last4: String
    var expirationMonth: Int
    var expirationYear: Int
    var billingAddressID: UUID?
    let createdAt: Date
    var updatedAt: Date
    var isSynchronizable: Bool

    var displayTitle: String {
        let trimmed = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? brand.displayName : trimmed
    }

    var maskedSummary: String {
        "\(brand.displayName) •••• \(last4)"
    }

    var formattedExpiration: String {
        "\(expirationMonthTwoDigit)/\(expirationYearTwoDigit)"
    }

    var expirationMonthTwoDigit: String {
        Self.zeroPadded(expirationMonth, width: 2)
    }

    var expirationYearTwoDigit: String {
        Self.zeroPadded(expirationYear % 100, width: 2)
    }

    var expirationYearFourDigit: String {
        Self.zeroPadded(expirationYear, width: 4)
    }

    private static func zeroPadded(_ value: Int, width: Int) -> String {
        let digits = String(max(0, value))
        guard digits.count < width else { return digits }
        return String(repeating: "0", count: width - digits.count) + digits
    }

    // MARK: - Initializers

    init(
        id: UUID = UUID(),
        spaceID: UUID,
        nickname: String = "",
        cardholderName: String,
        brand: PaymentCardBrand,
        last4: String,
        expirationMonth: Int,
        expirationYear: Int,
        billingAddressID: UUID? = nil,
        createdAt: Date = .now,
        updatedAt: Date? = nil,
        isSynchronizable: Bool = false
    ) {
        self.id = id
        self.spaceID = spaceID
        self.nickname = nickname
        self.cardholderName = cardholderName
        self.brand = brand
        self.last4 = last4
        self.expirationMonth = expirationMonth
        self.expirationYear = expirationYear
        self.billingAddressID = billingAddressID
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        self.isSynchronizable = isSynchronizable
    }

    // MARK: - Actions - Matching

    func matches(query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let fields = [nickname, cardholderName, brand.displayName, last4, formattedExpiration]
        return fields.contains { $0.localizedStandardContains(trimmed) }
    }

    func copied(to destinationSpaceID: UUID) -> Self {
        Self(
            id: id,
            spaceID: destinationSpaceID,
            nickname: nickname,
            cardholderName: cardholderName,
            brand: brand,
            last4: last4,
            expirationMonth: expirationMonth,
            expirationYear: expirationYear,
            billingAddressID: billingAddressID,
            createdAt: createdAt,
            updatedAt: updatedAt,
            isSynchronizable: isSynchronizable
        )
    }
}
