import SwiftUI

struct MobileOnboardingWelcomePage: View {
    // MARK: - Variables

    let action: BrowserOnboardingWelcomeAction
    let primaryTitle: String
    let status: String?
    let primaryAction: () -> Void
    let setupWithoutCloudAction: () -> Void

    // MARK: - Actions - Presentation

    var body: some View {
        ScrollView {
            VStack(spacing: OdeSpacing.large) {
                BrowserOnboardingWelcomeIllustration()
                    .frame(maxWidth: 240)
                    .padding(.bottom, OdeSpacing.small)
                VStack(spacing: OdeSpacing.small) {
                    Text("Welcome to Ode")
                        .font(.largeTitle.weight(.bold))
                        .accessibilityAddTraits(.isHeader)
                    Text("Spaces, pinned tabs, and quiet browsing for iPhone and iPad.")
                        .font(.body)
                        .foregroundStyle(OdeBrandTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let status {
                    HStack(spacing: OdeSpacing.small) {
                        if action.waitsOnCloud { ProgressView().controlSize(.small) }
                        Text(status)
                            .font(.callout)
                            .foregroundStyle(OdeBrandTheme.textSecondary)
                    }
                    .padding(.top, OdeSpacing.extraSmall)
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: 420)
            .padding(.horizontal, OdeSpacing.extraExtraLarge)
            .padding(.vertical, OdeSpacing.extraLarge)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: OdeSpacing.small) {
                Button(action: primaryAction) {
                    HStack(spacing: OdeSpacing.small) {
                        if action.waitsOnCloud { ProgressView().controlSize(.small) }
                        Text(primaryTitle)
                            .lineLimit(1)
                        if !action.waitsOnCloud {
                            Image(systemName: "arrow.right")
                                .font(.body.weight(.semibold))
                        }
                    }
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 50)
                }
                .buttonStyle(.odePrimary)
                .controlSize(.large)
                .disabled(action.waitsOnCloud)
                .accessibilityIdentifier(BrowserMobileAccessibilityID.welcomeContinue)

                if action.offersSetupWithoutCloud {
                    Button(action: setupWithoutCloudAction) {
                        Text("Set Up Without iCloud")
                            .font(.subheadline.weight(.semibold))
                            .frame(minHeight: OdeLayout.minimumHitTarget)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(OdeBrandTheme.textSecondary)
                    .accessibilityIdentifier(BrowserMobileAccessibilityID.welcomeSetupWithoutCloud)
                }
            }
            .frame(maxWidth: MobileOnboardingLayout.pageActionsMaximumWidth)
            .padding(.horizontal, OdeSpacing.extraLarge)
            .padding(.top, OdeSpacing.medium)
            .padding(.bottom, OdeSpacing.large)
            .frame(maxWidth: .infinity)
        }
        .background(OdeBrandTheme.canvas)
        .foregroundStyle(OdeBrandTheme.textDisplay)
    }
}
