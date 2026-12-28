import Foundation

enum CredentialKeychainNamespace {
    // MARK: - Static Variables

    static let productionPrefix = ProductIdentity.serviceNamespace
    static let passwordItemLabel = "Ode Password"
    static let addressItemLabel = "Ode Address"
    static let paymentCardItemLabel = "Ode Payment Card"

    private static let passwordSuffix = ".credential"
    private static let addressSuffix = ".autofill-address"
    private static let paymentCardSuffix = ".autofill-card"

    // MARK: - Actions - Services

    static func service(
        for spaceID: UUID,
        prefix: String = productionPrefix
    ) -> String {
        "\(prefix).space.\(spaceID.uuidString.lowercased())\(passwordSuffix)"
    }

    static func addressService(
        for spaceID: UUID,
        prefix: String = productionPrefix
    ) -> String {
        "\(prefix).space.\(spaceID.uuidString.lowercased())\(addressSuffix)"
    }

    static func paymentCardService(
        for spaceID: UUID,
        prefix: String = productionPrefix
    ) -> String {
        "\(prefix).space.\(spaceID.uuidString.lowercased())\(paymentCardSuffix)"
    }

    static func itemLabel(forService service: String) -> String {
        if service.hasSuffix(addressSuffix) {
            return addressItemLabel
        }
        if service.hasSuffix(paymentCardSuffix) {
            return paymentCardItemLabel
        }
        return passwordItemLabel
    }
}
