import SwiftUI

/// A compact welcome with what Ode is, Ode's cast and the next action close
/// at hand. Its headline sits where every setup page's does, and the cast
/// takes the middle of the room below the button.
struct BrowserOnboardingWelcomePage: View {
    // MARK: - Static Variables

    /// The cast's widest, which a short window narrows to fit.
    static let castWidth: CGFloat = 512

    // MARK: - Variables

    let action: BrowserOnboardingWelcomeAction
    let continueSetup: () -> Void
    let setUpWithoutCloud: () -> Void
    let openOde: () -> Void

    // MARK: - Actions - Presentation

    var body: some View {
        VStack(spacing: 0) {
            introduction
                .frame(maxWidth: 640)
                .padding(.top, BrowserOnboardingStageMetrics.headlineTop)
            BrowserOnboardingWelcomeIllustration()
                .frame(maxWidth: Self.castWidth)
                .padding(.vertical, OdeSpacing.section)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.horizontal, BrowserOnboardingStageMetrics.inset)
    }

    private var introduction: some View {
        VStack(spacing: 0) {
            BrowserOnboardingHeadline("Welcome to Ode")
                .multilineTextAlignment(.center)
            BrowserOnboardingBodyText(
                "A Mac browser with one Command Bar for everything and tabs that stay in order."
            )
            .padding(.top, OdeSpacing.medium)
            Text("No Ode account · AI stays off until you turn it on · Free and open source")
                .font(OdeTypography.sans(13, weight: .medium))
                .foregroundStyle(OdeBrandTheme.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, OdeSpacing.small)
            BrowserOnboardingWelcomeCallToAction(
                action: action,
                perform: performAction,
                setUpWithoutCloud: setUpWithoutCloud
            )
            .padding(.top, OdeSpacing.section)
        }
    }

    // MARK: - Actions - Navigation

    private func performAction() {
        guard !action.waits else { return }
        if action.opensOde {
            openOde()
        } else {
            continueSetup()
        }
    }
}
