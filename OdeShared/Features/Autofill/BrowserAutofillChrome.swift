import LocalAuthentication
import SwiftUI

/// In-page address and payment card suggestion flyout anchored under the
/// focused field, reusing `BrowserCredentialPromptSurface` and Space accent
/// tokens. Payment cards always pass Touch ID or device owner authentication
/// immediately before reading Keychain secret data.
struct BrowserAutofillChrome: View {
    // MARK: - Variables

    let request: BrowserAutofillFillRequest?
    let port: BrowserAutofillFillPort
    let browser: BrowserStore
    let capabilities: BrowserInteractionCapabilities

    // MARK: - Actions - View

    var body: some View {
        if let request {
            BrowserCredentialChromePlacement(
                field: anchoredField,
                metrics: BrowserCredentialPromptMetrics.resolve(capabilities)
            ) { metrics in
                BrowserAutofillSuggestionPrompt(
                    request: request,
                    port: port,
                    browser: browser,
                    metrics: metrics
                )
            }
        }
    }

    private var anchoredField: CGRect? {
        guard let rect = request?.fieldRect else { return nil }
        let scale = port.contentScale
        guard scale.isFinite, scale > 0 else { return nil }
        return CGRect(
            x: rect.x * scale,
            y: rect.y * scale,
            width: rect.width * scale,
            height: rect.height * scale
        )
    }
}

private struct BrowserAutofillSuggestionPrompt: View {
    // MARK: - Variables

    let request: BrowserAutofillFillRequest
    let port: BrowserAutofillFillPort
    let browser: BrowserStore
    let metrics: BrowserCredentialPromptMetrics

    @State private var model = BrowserAutofillSuggestionModel()
    @State private var isAuthenticating = false
    @State private var fillErrorMessage: String?

    @Environment(\.spaceAccent) private var accent

    private var spaceName: String {
        browser.spaceModel(port.spaceID)?.settings.name ?? String(localized: "this Space")
    }

    private var headerSymbol: String {
        request.kind == .paymentCard ? "creditcard" : "mappin.and.ellipse"
    }

    private var headerTitle: String {
        request.kind == .paymentCard
            ? String(localized: "Payment Cards in \(spaceName)")
            : String(localized: "Addresses in \(spaceName)")
    }

    // MARK: - Actions - View

    var body: some View {
        BrowserCredentialPromptSurface(
            accessibilityLabel: Text(headerTitle),
            accessibilityIdentifier: request.kind == .paymentCard
                ? "crest-payment-card-suggestions" : "crest-address-suggestions",
            width: metrics.fillPromptWidth,
            metrics: metrics
        ) {
            VStack(alignment: .leading, spacing: BrowserCredentialPromptMetrics.contentSpacing) {
                headerRow
                if request.isCrossOriginFrame {
                    BrowserCredentialCrossOriginNotice(
                        message: request.kind == .paymentCard
                            ? "Embedded payment form from \(request.origin.description)"
                            : "Embedded form from \(request.origin.description)"
                    )
                }
                suggestionBody
                if model.hasFailed {
                    BrowserCredentialPromptError(
                        request.kind == .paymentCard
                            ? "Ode couldn’t read this Space’s payment cards."
                            : "Ode couldn’t read this Space’s addresses."
                    )
                }
                if let fillErrorMessage {
                    BrowserCredentialPromptError(verbatim: fillErrorMessage)
                }
            }
        }
        .task(id: request.id) {
            fillErrorMessage = nil
            await model.load(request, in: port.spaceID, using: browser)
        }
        .onDisappear(perform: model.cancel)
    }

    private var headerRow: some View {
        HStack(spacing: BrowserCredentialPromptMetrics.headerSpacing) {
            Image(systemName: headerSymbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(accent.text)
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: BrowserCredentialPromptMetrics.headerTextSpacing) {
                Text(headerTitle)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                Text(request.origin.description)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: BrowserCredentialPromptMetrics.headerSpacerLength)
            Button("Close", systemImage: "xmark", action: port.dismiss)
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .frame(width: metrics.closeControlSize, height: metrics.closeControlSize)
                .contentShape(.rect)
        }
    }

    @ViewBuilder
    private var suggestionBody: some View {
        if model.isLoading || isAuthenticating {
            ProgressView(isAuthenticating ? "Authenticating…" : "Checking this Space…")
                .controlSize(.small)
                .frame(minHeight: metrics.suggestionStateMinimumHeight)
        } else if request.kind == .paymentCard {
            paymentCardList
        } else {
            addressList
        }
    }

    @ViewBuilder
    private var addressList: some View {
        if model.addresses.isEmpty {
            Label("No addresses saved in this Space", systemImage: "mappin.slash")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(model.addresses) { address in
                    BrowserAutofillSuggestionRow(
                        symbolName: "mappin.and.ellipse",
                        title: address.displayTitle,
                        detail: address.summaryLine,
                        showsTouchIDBadge: false,
                        metrics: metrics
                    ) {
                        fillAddress(address)
                    }
                }
            }
            .padding(.horizontal, -metrics.suggestionRowHighlightBleed)
        }
    }

    @ViewBuilder
    private var paymentCardList: some View {
        if model.paymentCards.isEmpty {
            Label("No payment cards saved in this Space", systemImage: "creditcard")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(model.paymentCards) { card in
                    BrowserAutofillSuggestionRow(
                        symbolName: "creditcard",
                        title: card.displayTitle,
                        detail: "\(card.maskedSummary) · Exp \(card.formattedExpiration)",
                        showsTouchIDBadge: true,
                        metrics: metrics
                    ) {
                        fillPaymentCard(card)
                    }
                }
            }
            .padding(.horizontal, -metrics.suggestionRowHighlightBleed)
        }
    }

    // MARK: - Actions - Filling

    private func fillAddress(_ address: AutofillAddressDescriptor) {
        fillErrorMessage = nil
        Task { @MainActor in
            do {
                try await port.fillAddress(address, request.id)
            } catch {
                fillErrorMessage = String(localized: "The form changed before Ode could fill it.")
            }
        }
    }

    private func fillPaymentCard(_ descriptor: PaymentCardDescriptor) {
        guard !isAuthenticating else { return }
        fillErrorMessage = nil
        isAuthenticating = true
        let assignment = BrowserSpaceRuntimeAssignment(spaceID: port.spaceID, profileID: port.profileID)
        let reason = String(
            localized: "Authenticate to fill \(descriptor.maskedSummary) into \(request.origin.host)."
        )
        Task { @MainActor in
            defer { isAuthenticating = false }
            do {
                let card = try await BrowserAutofillSensitiveAccess(browser: browser).authorizePaymentCardFill(
                    cardID: descriptor.id,
                    matching: assignment,
                    requestID: request.id,
                    expectedOrigin: request.origin,
                    currentRequest: port.currentRequest,
                    reason: reason
                )
                try await port.fillPaymentCard(card, request.id)
            } catch BrowserAutofillSensitiveAccessError.authenticationDenied {
                return
            } catch let error as LAError where Self.isUserCancellation(error) {
                return
            } catch {
                fillErrorMessage = String(localized: "Ode couldn’t verify and fill that payment card.")
            }
        }
    }

    private static func isUserCancellation(_ error: LAError) -> Bool {
        switch error.code {
        case .userCancel, .appCancel, .systemCancel: true
        default: false
        }
    }
}

private struct BrowserAutofillSuggestionRow: View {
    // MARK: - Variables

    let symbolName: String
    let title: String
    let detail: String
    let showsTouchIDBadge: Bool
    let metrics: BrowserCredentialPromptMetrics
    let fill: () -> Void

    // MARK: - Actions - View

    var body: some View {
        Button(action: fill) {
            HStack(spacing: BrowserCredentialPromptMetrics.suggestionRowSpacing) {
                Image(systemName: symbolName)
                    .font(.system(size: BrowserCredentialPromptMetrics.suggestionRowIconSize))
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: BrowserCredentialPromptMetrics.suggestionRowTextSpacing) {
                    Text(title)
                        .font(.callout)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if !detail.isEmpty {
                        Text(detail)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Spacer(minLength: BrowserCredentialPromptMetrics.suggestionRowSpacerLength)
                if showsTouchIDBadge {
                    Image(systemName: "touchid")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Requires authentication")
                }
                Image(systemName: "arrow.right.circle.fill")
                    .foregroundStyle(.tint)
            }
            .padding(.horizontal, metrics.suggestionRowHighlightBleed)
            .frame(maxWidth: .infinity, minHeight: metrics.suggestionRowMinimumHeight, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(
            BrowserAutofillSuggestionRowStyle(highlightCornerRadius: metrics.suggestionRowHighlightCornerRadius)
        )
        .padding(.vertical, metrics.suggestionRowVerticalPadding)
    }
}

private struct BrowserAutofillSuggestionRowStyle: ButtonStyle {
    // MARK: - Variables

    let highlightCornerRadius: CGFloat?

    // MARK: - Actions - Style

    @ViewBuilder
    func makeBody(configuration: Configuration) -> some View {
        if let highlightCornerRadius {
            configuration.label
                .odeHoverSurface(cornerRadius: highlightCornerRadius, isPressed: configuration.isPressed)
        } else {
            configuration.label
        }
    }
}
