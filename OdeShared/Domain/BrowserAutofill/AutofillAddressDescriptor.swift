import Foundation

/// A saved shipping or billing address scoped to one Space.
struct AutofillAddressDescriptor: Identifiable, Codable, Equatable, Sendable {
    // MARK: - Variables

    let id: UUID
    let spaceID: UUID
    var label: String
    var fullName: String
    var streetLine1: String
    var streetLine2: String
    var city: String
    var region: String
    var postalCode: String
    var countryCode: String
    var phone: String
    var email: String
    let createdAt: Date
    var updatedAt: Date
    var isSynchronizable: Bool

    var displayTitle: String {
        let candidates = [label, fullName, streetLine1, email]
        for candidate in candidates {
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return String(localized: "Address")
    }

    var summaryLine: String {
        let cityRegionPostal = [
            city.trimmingCharacters(in: .whitespacesAndNewlines),
            region.trimmingCharacters(in: .whitespacesAndNewlines),
            postalCode.trimmingCharacters(in: .whitespacesAndNewlines),
        ]
        .filter { !$0.isEmpty }
        .joined(separator: " ")
        let parts = [
            streetLine1.trimmingCharacters(in: .whitespacesAndNewlines),
            cityRegionPostal,
            countryCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
        ]
        .filter { !$0.isEmpty }
        if !parts.isEmpty {
            return parts.joined(separator: ", ")
        }
        let fallback = [email, phone]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        return fallback ?? ""
    }

    var givenName: String {
        let parts = nameParts
        return parts.first ?? ""
    }

    var familyName: String {
        let parts = nameParts
        guard parts.count > 1 else { return "" }
        return parts.dropFirst().joined(separator: " ")
    }

    var fullStreetAddress: String {
        [streetLine1, streetLine2]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    private var nameParts: [String] {
        fullName
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
    }

    // MARK: - Initializers

    init(
        id: UUID = UUID(),
        spaceID: UUID,
        label: String = "",
        fullName: String,
        streetLine1: String = "",
        streetLine2: String = "",
        city: String = "",
        region: String = "",
        postalCode: String = "",
        countryCode: String = "",
        phone: String = "",
        email: String = "",
        createdAt: Date = .now,
        updatedAt: Date? = nil,
        isSynchronizable: Bool = false
    ) {
        self.id = id
        self.spaceID = spaceID
        self.label = label
        self.fullName = fullName
        self.streetLine1 = streetLine1
        self.streetLine2 = streetLine2
        self.city = city
        self.region = region
        self.postalCode = postalCode
        self.countryCode = countryCode
        self.phone = phone
        self.email = email
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        self.isSynchronizable = isSynchronizable
    }

    // MARK: - Actions - Matching

    func matches(query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let fields = [label, fullName, streetLine1, streetLine2, city, region, postalCode, countryCode, phone, email]
        return fields.contains { $0.localizedStandardContains(trimmed) }
    }

    func copied(to destinationSpaceID: UUID) -> Self {
        Self(
            id: id,
            spaceID: destinationSpaceID,
            label: label,
            fullName: fullName,
            streetLine1: streetLine1,
            streetLine2: streetLine2,
            city: city,
            region: region,
            postalCode: postalCode,
            countryCode: countryCode,
            phone: phone,
            email: email,
            createdAt: createdAt,
            updatedAt: updatedAt,
            isSynchronizable: isSynchronizable
        )
    }
}
