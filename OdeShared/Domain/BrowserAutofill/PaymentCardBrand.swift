import Foundation

/// A payment card network with its stored spelling, display label, security code
/// length and IIN prefix matcher.
struct PaymentCardBrand: Hashable, Sendable {
    // MARK: - Static Variables

    static let visa = Self(
        name: "visa",
        displayName: "Visa",
        securityCodeLength: 3,
        symbolName: "creditcard.fill",
        matchesDigits: { digits in digits.hasPrefix("4") }
    )

    static let mastercard = Self(
        name: "mastercard",
        displayName: "Mastercard",
        securityCodeLength: 3,
        symbolName: "creditcard.fill",
        matchesDigits: { digits in
            if let prefix2 = Int(digits.prefix(2)), (51...55).contains(prefix2) {
                return true
            }
            if digits.count >= 4, let prefix4 = Int(digits.prefix(4)), (2221...2720).contains(prefix4) {
                return true
            }
            return false
        }
    )

    static let americanExpress = Self(
        name: "american_express",
        displayName: "American Express",
        securityCodeLength: 4,
        symbolName: "creditcard.fill",
        matchesDigits: { digits in digits.hasPrefix("34") || digits.hasPrefix("37") }
    )

    static let discover = Self(
        name: "discover",
        displayName: "Discover",
        securityCodeLength: 3,
        symbolName: "creditcard.fill",
        matchesDigits: { digits in
            if digits.hasPrefix("6011") || digits.hasPrefix("65") {
                return true
            }
            if digits.count >= 3, let prefix3 = Int(digits.prefix(3)), (644...649).contains(prefix3) {
                return true
            }
            if digits.count >= 6, let prefix6 = Int(digits.prefix(6)), (622126...622925).contains(prefix6) {
                return true
            }
            return false
        }
    )

    static let other = Self(
        name: "other",
        displayName: "Card",
        securityCodeLength: 3,
        symbolName: "creditcard",
        matchesDigits: { _ in true }
    )

    static let all: [PaymentCardBrand] = [visa, mastercard, americanExpress, discover, other]

    private static let detectedBrands: [PaymentCardBrand] = [visa, mastercard, americanExpress, discover]

    // MARK: - Variables

    let name: String
    let displayName: String
    let securityCodeLength: Int
    let symbolName: String
    private let matchesDigits: @Sendable (String) -> Bool

    // MARK: - Initializers

    private init(
        name: String,
        displayName: String,
        securityCodeLength: Int,
        symbolName: String,
        matchesDigits: @escaping @Sendable (String) -> Bool
    ) {
        self.name = name
        self.displayName = displayName
        self.securityCodeLength = securityCodeLength
        self.symbolName = symbolName
        self.matchesDigits = matchesDigits
    }

    // MARK: - Actions - Detection

    static func named(_ name: String?) -> Self? {
        guard let name else { return nil }
        return all.first { $0.name == name }
    }

    static func digitsOnly(_ raw: String) -> String {
        String(raw.filter { $0.isASCII && $0.isNumber })
    }

    static func detect(cardNumber: String) -> Self {
        let digits = digitsOnly(cardNumber)
        guard !digits.isEmpty else { return .other }
        return detectedBrands.first { $0.matchesDigits(digits) } ?? .other
    }

    static func isValidLuhn(_ cardNumber: String) -> Bool {
        let digits = digitsOnly(cardNumber)
        guard (12...19).contains(digits.count) else { return false }
        var sum = 0
        var shouldDouble = false
        for character in digits.reversed() {
            guard let digit = character.wholeNumberValue else { return false }
            if shouldDouble {
                let doubled = digit * 2
                sum += doubled > 9 ? doubled - 9 : doubled
            } else {
                sum += digit
            }
            shouldDouble.toggle()
        }
        return sum % 10 == 0
    }

    // MARK: - Actions - Equality

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.name == rhs.name
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(name)
    }
}

extension PaymentCardBrand: Codable {
    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = Self.named(raw) ?? .other
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(name)
    }
}
