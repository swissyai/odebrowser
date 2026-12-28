import Foundation

/// A payment card with its secret number and optional security code.
/// Deliberately NOT `Codable` so secrets can never enter session JSON,
/// exports or CloudKit; only `AutofillKeychainCodec` encodes them into
/// Keychain `kSecValueData`.
struct BrowserPaymentCard: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    // MARK: - Variables

    let descriptor: PaymentCardDescriptor
    let cardNumber: String
    let securityCode: String

    var description: String {
        "BrowserPaymentCard(id: \(descriptor.id.uuidString), spaceID: \(descriptor.spaceID.uuidString), "
            + "brand: \(descriptor.brand.name), last4: \(descriptor.last4), "
            + "cardNumber: <redacted>, securityCode: <redacted>)"
    }

    var debugDescription: String { description }

    var formattedCardNumber: String {
        let digits = PaymentCardBrand.digitsOnly(cardNumber)
        if descriptor.brand == .americanExpress {
            return Self.grouped(digits, sizes: [4, 6, 5])
        }
        return Self.grouped(digits, sizes: [4, 4, 4, 4, 3])
    }

    // MARK: - Initializers

    init(
        descriptor: PaymentCardDescriptor,
        cardNumber: String,
        securityCode: String = ""
    ) {
        self.descriptor = descriptor
        self.cardNumber = PaymentCardBrand.digitsOnly(cardNumber)
        self.securityCode = PaymentCardBrand.digitsOnly(securityCode)
    }

    // MARK: - Actions - Formatting

    private static func grouped(_ digits: String, sizes: [Int]) -> String {
        var groups: [Substring] = []
        var cursor = digits.startIndex
        for size in sizes where cursor < digits.endIndex {
            let end = digits.index(cursor, offsetBy: size, limitedBy: digits.endIndex) ?? digits.endIndex
            groups.append(digits[cursor..<end])
            cursor = end
        }
        if cursor < digits.endIndex {
            groups.append(digits[cursor...])
        }
        return groups.joined(separator: " ")
    }
}
