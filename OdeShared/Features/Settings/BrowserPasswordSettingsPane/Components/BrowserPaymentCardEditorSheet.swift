import SwiftUI

/// Sheet for adding, viewing (after Touch ID), copying (with 60s expiring
/// clipboard lease), or editing a per-Space payment card.
struct BrowserPaymentCardEditorSheet: View {
    // MARK: - Variables

    let browser: BrowserStore
    let request: BrowserPaymentCardEditorRequest
    let save: (BrowserPaymentCard) async -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var nickname: String
    @State private var cardholderName: String
    @State private var cardNumber: String
    @State private var expirationMonthText: String
    @State private var expirationYearText: String
    @State private var securityCode: String
    @State private var revealLease: BrowserAutofillSecretLease?
    @State private var validationMessage: String?
    @State private var isSaving = false
    @State private var isAuthenticating = false

    private var detectedBrand: PaymentCardBrand {
        PaymentCardBrand.detect(cardNumber: cardNumber)
    }

    private var isNumberVisible: Bool {
        request.existing == nil || revealLease?.cardNumber() != nil
    }

    private var canSave: Bool {
        !isSaving && !PaymentCardBrand.digitsOnly(cardNumber).isEmpty
    }

    // MARK: - Initializers

    init(
        browser: BrowserStore,
        request: BrowserPaymentCardEditorRequest,
        save: @escaping (BrowserPaymentCard) async -> Bool
    ) {
        self.browser = browser
        self.request = request
        self.save = save
        let existing = request.existing
        _nickname = State(initialValue: existing?.descriptor.nickname ?? "")
        _cardholderName = State(initialValue: existing?.descriptor.cardholderName ?? "")
        _cardNumber = State(initialValue: existing?.cardNumber ?? "")
        _expirationMonthText = State(
            initialValue: existing.map { $0.descriptor.expirationMonthTwoDigit } ?? ""
        )
        _expirationYearText = State(
            initialValue: existing.map { $0.descriptor.expirationYearFourDigit } ?? ""
        )
        _securityCode = State(initialValue: existing?.securityCode ?? "")
        _revealLease = State(initialValue: existing.map { .reveal(card: $0) })
    }

    // MARK: - Actions - View

    var body: some View {
        NavigationStack {
            Form {
                cardFieldsSection
                if request.existing != nil {
                    secretActionsSection
                }
                if let validationMessage {
                    Section {
                        Label(validationMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(OdeColor.danger)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(request.existing == nil ? "Add Payment Card" : "Payment Card")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { submit() }
                        .disabled(!canSave)
                }
            }
            .task(id: revealLease?.expiration) {
                guard let expiration = revealLease?.expiration else { return }
                let delay = max(0, expiration.timeIntervalSinceNow)
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled, revealLease?.expiration == expiration else { return }
                revealLease = nil
            }
        }
        #if os(macOS)
            .frame(minWidth: 420, minHeight: 420)
        #endif
    }

    private var cardFieldsSection: some View {
        Section {
            TextField("Nickname (Optional)", text: $nickname)
            TextField("Cardholder Name", text: $cardholderName)
            if isNumberVisible {
                TextField("Card Number", text: $cardNumber)
            } else {
                SecureField("Card Number", text: $cardNumber)
            }
            HStack {
                TextField("Month (MM)", text: $expirationMonthText)
                TextField("Year (YYYY)", text: $expirationYearText)
            }
            if isNumberVisible {
                TextField("Security Code (CVC)", text: $securityCode)
            } else {
                SecureField("Security Code (CVC)", text: $securityCode)
            }
        } header: {
            HStack {
                Text("Card Details")
                Spacer()
                Label(detectedBrand.displayName, systemImage: detectedBrand.symbolName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } footer: {
            OdeFormFootnote(
                "Card numbers and security codes are encrypted in your Keychain and never included in Ode exports."
            )
        }
    }

    private var secretActionsSection: some View {
        Section("Quick Copy") {
            Button("Copy Card Number", systemImage: "doc.on.doc") {
                copyCardSecret(isSecurityCode: false)
            }
            .disabled(isAuthenticating)
            if !PaymentCardBrand.digitsOnly(securityCode).isEmpty {
                Button("Copy Security Code", systemImage: "doc.on.doc") {
                    copyCardSecret(isSecurityCode: true)
                }
                .disabled(isAuthenticating)
            }
            if request.existing != nil, !isNumberVisible {
                Button("Reveal Card Details", systemImage: "touchid") {
                    reauthenticateReveal()
                }
                .disabled(isAuthenticating)
            }
        }
    }

    // MARK: - Actions - Saving & Copying

    private func reauthenticateReveal() {
        guard let existing = request.existing, !isAuthenticating else { return }
        isAuthenticating = true
        let assignment = BrowserSpaceRuntimeAssignment(spaceID: request.spaceID, profileID: request.profileID)
        Task { @MainActor in
            defer { isAuthenticating = false }
            if let card = try? await BrowserAutofillSensitiveAccess(browser: browser).revealPaymentCard(
                id: existing.descriptor.id,
                matching: assignment,
                reason: String(localized: "Authenticate to reveal \(existing.descriptor.maskedSummary).")
            ) {
                revealLease = .reveal(card: card)
            }
        }
    }

    private func copyCardSecret(isSecurityCode: Bool) {
        if let active = isSecurityCode ? revealLease?.securityCode() : revealLease?.cardNumber(), !active.isEmpty {
            let lease = BrowserAutofillSecretLease.clipboard(secret: active)
            if BrowserCredentialClipboard.write(lease) {
                BrowserNoticeCenter.shared.post(.copied)
            }
            return
        }
        guard let existing = request.existing, !isAuthenticating else { return }
        isAuthenticating = true
        let assignment = BrowserSpaceRuntimeAssignment(spaceID: request.spaceID, profileID: request.profileID)
        Task { @MainActor in
            defer { isAuthenticating = false }
            if let card = try? await BrowserAutofillSensitiveAccess(browser: browser).revealPaymentCard(
                id: existing.descriptor.id,
                matching: assignment,
                reason: String(localized: "Authenticate to copy details for \(existing.descriptor.maskedSummary).")
            ) {
                let value = isSecurityCode ? card.securityCode : card.cardNumber
                guard !value.isEmpty else { return }
                let lease = BrowserAutofillSecretLease.clipboard(secret: value)
                if BrowserCredentialClipboard.write(lease) {
                    BrowserNoticeCenter.shared.post(.copied)
                }
            }
        }
    }

    private func submit() {
        let digits = PaymentCardBrand.digitsOnly(cardNumber)
        guard PaymentCardBrand.isValidLuhn(digits) else {
            validationMessage = String(localized: "Enter a valid payment card number.")
            return
        }
        guard let month = Int(expirationMonthText.trimmingCharacters(in: .whitespaces)),
            (1...12).contains(month),
            let parsedYear = Self.normalizedYear(expirationYearText)
        else {
            validationMessage = String(localized: "Enter a valid expiration month (01–12) and year.")
            return
        }
        let cvc = PaymentCardBrand.digitsOnly(securityCode)
        guard cvc.isEmpty || (3...4).contains(cvc.count) else {
            validationMessage = String(localized: "Security code must be 3 or 4 digits.")
            return
        }

        validationMessage = nil
        isSaving = true
        let descriptor = PaymentCardDescriptor(
            id: request.existing?.descriptor.id ?? UUID(),
            spaceID: request.existing?.descriptor.spaceID ?? request.spaceID,
            nickname: nickname.trimmingCharacters(in: .whitespacesAndNewlines),
            cardholderName: cardholderName.trimmingCharacters(in: .whitespacesAndNewlines),
            brand: PaymentCardBrand.detect(cardNumber: digits),
            last4: String(digits.suffix(4)),
            expirationMonth: month,
            expirationYear: parsedYear,
            billingAddressID: request.existing?.descriptor.billingAddressID,
            createdAt: request.existing?.descriptor.createdAt ?? .now,
            updatedAt: .now,
            isSynchronizable: request.existing?.descriptor.isSynchronizable ?? false
        )
        let card = BrowserPaymentCard(descriptor: descriptor, cardNumber: digits, securityCode: cvc)
        Task { @MainActor in
            defer { isSaving = false }
            if await save(card) {
                dismiss()
            }
        }
    }

    private static func normalizedYear(_ raw: String) -> Int? {
        let digits = PaymentCardBrand.digitsOnly(raw)
        guard let number = Int(digits) else { return nil }
        if digits.count == 2 { return 2000 + number }
        guard digits.count == 4, (2000...2150).contains(number) else { return nil }
        return number
    }
}
