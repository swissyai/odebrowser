import SwiftUI

/// Addresses and Payment Cards sections under an unlocked Space in Settings >
/// Passwords. Compiles on both macOS and iOS.
struct BrowserAutofillSettingsSections: View {
    // MARK: - Variables

    let browser: BrowserStore
    let space: SpaceModel
    let spaceAccess: BrowserSpaceAccessController
    let layout: BrowserPasswordSettingsLayout
    let autofill: BrowserAutofillSpaceStore
    let searchText: String
    let requestDeleteAddress: (AutofillAddressDescriptor) -> Void
    let requestDeleteCard: (PaymentCardDescriptor) -> Void

    private var filteredAddresses: [AutofillAddressDescriptor] {
        autofill.addresses.filter { $0.matches(query: searchText) }
    }

    private var filteredCards: [PaymentCardDescriptor] {
        autofill.paymentCards.filter { $0.matches(query: searchText) }
    }

    // MARK: - Actions - View

    var body: some View {
        addressSection
        paymentCardSection
        if let errorMessage = autofill.errorMessage {
            Section {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(OdeColor.danger)
            }
        }
    }

    private var addressSection: some View {
        Section {
            Toggle(
                "Autofill Addresses",
                isOn: browser.credentialPreferenceBinding(\.autofillsAddresses, in: space)
            )
            .disabled(!space.settings.credentialPreferences.isEnabled)
            .accessibilityIdentifier("space-autofill-addresses-enabled")

            if layout.showsSavedPasswords {
                Button("Add Address…", systemImage: "plus") {
                    autofill.addressEditorRequest = BrowserAutofillAddressEditorRequest(spaceID: space.id)
                }
                .accessibilityIdentifier("add-space-address")

                addressList
            }
        } header: {
            Text("Addresses")
        } footer: {
            OdeFormFootnote(
                "Addresses stay scoped to this Space and its Sub-Space group in your Keychain."
            )
        }
    }

    @ViewBuilder
    private var addressList: some View {
        let items = filteredAddresses
        if autofill.isLoading {
            ProgressView("Reading saved addresses…")
                .frame(maxWidth: .infinity)
        } else if items.isEmpty {
            Text(searchText.isEmpty ? "No saved addresses" : "No matching addresses")
                .foregroundStyle(.secondary)
        } else {
            OdeFormRows(items) { address in
                BrowserAutofillAddressRow(
                    address: address,
                    space: space.identity,
                    edit: {
                        autofill.addressEditorRequest = BrowserAutofillAddressEditorRequest(
                            spaceID: space.id, existing: address
                        )
                    },
                    delete: { requestDeleteAddress(address) }
                )
            }
        }
    }

    private var paymentCardSection: some View {
        Section {
            Toggle(
                "Autofill Payment Cards",
                isOn: browser.credentialPreferenceBinding(\.autofillsPaymentCards, in: space)
            )
            .disabled(!space.settings.credentialPreferences.isEnabled)
            .accessibilityIdentifier("space-autofill-cards-enabled")

            if layout.showsSavedPasswords {
                Button("Add Payment Card…", systemImage: "plus") {
                    autofill.paymentCardEditorRequest = BrowserPaymentCardEditorRequest(
                        spaceID: space.id, profileID: space.profileID
                    )
                }
                .accessibilityIdentifier("add-space-payment-card")

                paymentCardList
            }
        } header: {
            Text("Payment Cards")
        } footer: {
            OdeFormFootnote(
                "Touch ID or your device password is required every time you view, copy, edit, or autofill a payment card."
            )
        }
    }

    @ViewBuilder
    private var paymentCardList: some View {
        let items = filteredCards
        if autofill.isLoading {
            ProgressView("Reading saved payment cards…")
                .frame(maxWidth: .infinity)
        } else if items.isEmpty {
            Text(searchText.isEmpty ? "No saved payment cards" : "No matching payment cards")
                .foregroundStyle(.secondary)
        } else {
            OdeFormRows(items) { card in
                BrowserPaymentCardRow(
                    card: card,
                    space: space.identity,
                    isAuthenticating: autofill.isAuthenticatingCard,
                    open: { autofill.openPaymentCardEditor(for: card, in: space, accessController: spaceAccess) },
                    delete: { requestDeleteCard(card) }
                )
            }
        }
    }
}

private struct BrowserAutofillAddressRow: View {
    // MARK: - Variables

    let address: AutofillAddressDescriptor
    let space: BrowserSpaceIdentity
    let edit: () -> Void
    let delete: () -> Void

    // MARK: - Actions - View

    var body: some View {
        HStack(spacing: OdeSpacing.small) {
            Button(action: edit) {
                HStack(spacing: OdeSpacing.medium) {
                    Image(systemName: "mappin.and.ellipse")
                        .foregroundStyle(space.accent.tint.color)
                        .frame(width: 22)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: OdeFormRowMetrics.titleSpacing) {
                        Text(address.displayTitle)
                            .font(OdeTypography.controlTitle)
                            .lineLimit(1)
                        if !address.summaryLine.isEmpty {
                            Text(address.summaryLine)
                                .font(OdeTypography.metadata)
                                .foregroundStyle(OdeColor.textSecondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: OdeSpacing.small)
                    Image(systemName: "chevron.forward")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)

            Menu("Address Actions", systemImage: "ellipsis.circle") {
                Group {
                    Button("Edit Address", systemImage: "pencil", action: edit)
                    Divider()
                    Button("Delete Address", systemImage: "trash", role: .destructive, action: delete)
                }
                .odeMenuActionLabelStyle()
            }
            .labelStyle(.iconOnly)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .frame(minHeight: OdeFormRowMetrics.minimumHeight)
        .contextMenu {
            Group {
                Button("Edit Address", systemImage: "pencil", action: edit)
                Button("Delete Address", systemImage: "trash", role: .destructive, action: delete)
            }
            .odeMenuActionLabelStyle()
        }
    }
}

private struct BrowserPaymentCardRow: View {
    // MARK: - Variables

    let card: PaymentCardDescriptor
    let space: BrowserSpaceIdentity
    let isAuthenticating: Bool
    let open: () -> Void
    let delete: () -> Void

    // MARK: - Actions - View

    var body: some View {
        HStack(spacing: OdeSpacing.small) {
            Button(action: open) {
                HStack(spacing: OdeSpacing.medium) {
                    Image(systemName: "creditcard")
                        .foregroundStyle(space.accent.tint.color)
                        .frame(width: 22)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: OdeFormRowMetrics.titleSpacing) {
                        Text(card.displayTitle)
                            .font(OdeTypography.controlTitle)
                            .lineLimit(1)
                        Text("\(card.maskedSummary) · Exp \(card.formattedExpiration)")
                            .font(OdeTypography.metadata)
                            .foregroundStyle(OdeColor.textSecondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: OdeSpacing.small)
                    Image(systemName: "touchid")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Protected with Touch ID")
                    Image(systemName: "chevron.forward")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)
            .disabled(isAuthenticating)

            Menu("Payment Card Actions", systemImage: "ellipsis.circle") {
                Group {
                    Button("View or Edit Card", systemImage: "touchid", action: open)
                    Divider()
                    Button("Delete Card", systemImage: "trash", role: .destructive, action: delete)
                }
                .odeMenuActionLabelStyle()
            }
            .labelStyle(.iconOnly)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .frame(minHeight: OdeFormRowMetrics.minimumHeight)
        .contextMenu {
            Group {
                Button("View or Edit Card", systemImage: "touchid", action: open)
                Button("Delete Card", systemImage: "trash", role: .destructive, action: delete)
            }
            .odeMenuActionLabelStyle()
        }
    }
}

struct BrowserAutofillSettingsPresentationModifier: ViewModifier {
    // MARK: - Variables

    let browser: BrowserStore
    let spaceAccess: BrowserSpaceAccessController
    @Bindable var autofill: BrowserAutofillSpaceStore
    let selectedSpaceID: UUID?
    @Binding var addressPendingDeletion: AutofillAddressDescriptor?
    @Binding var paymentCardPendingDeletion: PaymentCardDescriptor?

    private var addressDeletionPresented: Binding<Bool> {
        Binding(
            get: { addressPendingDeletion != nil },
            set: { if !$0 { addressPendingDeletion = nil } }
        )
    }

    private var cardDeletionPresented: Binding<Bool> {
        Binding(
            get: { paymentCardPendingDeletion != nil },
            set: { if !$0 { paymentCardPendingDeletion = nil } }
        )
    }

    // MARK: - Actions - View

    func body(content: Content) -> some View {
        content
            .sheet(item: $autofill.addressEditorRequest) { request in
                BrowserAutofillAddressEditorSheet(request: request) { address in
                    await autofill.saveAddress(address, reloading: selectedSpaceID, accessController: spaceAccess)
                }
            }
            .sheet(item: $autofill.paymentCardEditorRequest) { request in
                BrowserPaymentCardEditorSheet(browser: browser, request: request) { card in
                    await autofill.savePaymentCard(card, reloading: selectedSpaceID, accessController: spaceAccess)
                }
            }
            .alert("Delete Address?", isPresented: addressDeletionPresented, presenting: addressPendingDeletion) {
                address in
                Button("Delete", role: .destructive) {
                    addressPendingDeletion = nil
                    autofill.deleteAddress(address, reloading: selectedSpaceID, accessController: spaceAccess)
                }
                Button("Cancel", role: .cancel) {}
            } message: { address in
                Text("Delete “\(address.displayTitle)” from this Space? This cannot be undone.")
            }
            .alert("Delete Payment Card?", isPresented: cardDeletionPresented, presenting: paymentCardPendingDeletion) {
                card in
                Button("Delete", role: .destructive) {
                    paymentCardPendingDeletion = nil
                    autofill.deletePaymentCard(card, reloading: selectedSpaceID, accessController: spaceAccess)
                }
                Button("Cancel", role: .cancel) {}
            } message: { card in
                Text("Delete \(card.maskedSummary) from this Space? This cannot be undone.")
            }
    }
}
