import Foundation

extension CredentialPreferences {
    // MARK: - Static Variables

    /// A seeded Space offers to save passwords, addresses and payment cards,
    /// and sync them with iCloud, never to the system's passwords, unless told
    /// otherwise.
    static let seeded = CredentialPreferences(
        isEnabled: true,
        syncsOdePasswordsWithICloud: true,
        alsoOffersSaveToSystemPasswords: false,
        autofillsAddresses: true,
        autofillsPaymentCards: true
    )

    // MARK: - Initializers

    init(
        isEnabled: Bool,
        syncsOdePasswordsWithICloud: Bool,
        alsoOffersSaveToSystemPasswords: Bool
    ) {
        self.init(
            isEnabled: isEnabled,
            syncsOdePasswordsWithICloud: syncsOdePasswordsWithICloud,
            alsoOffersSaveToSystemPasswords: alsoOffersSaveToSystemPasswords,
            autofillsAddresses: isEnabled,
            autofillsPaymentCards: isEnabled
        )
    }
}
