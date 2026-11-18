import SwiftUI

/// A compact welcome with what Ode is, Ode's cast and the next action close
/// at hand. Its headline sits where every setup page's does.
struct BrowserOnboardingWelcomePage: View {
    // MARK: - Variables

    let action: BrowserOnboardingWelcomeAction
    let continueSetup: () -> Void
    let setUpWithoutCloud: () -> Void
    let openOde: () -> Void

    // MARK: - Actions - Presentation

    var body: some View {
        ScrollView {
            column
                .frame(maxWidth: 640)
                .padding(.horizontal, BrowserOnboardingStageMetrics.inset)
                .padding(.top, BrowserOnboardingStageMetrics.headlineTop)
                .padding(.bottom, BrowserOnboardingStageMetrics.inset)
                .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private var column: some View {
        VStack(spacing: 0) {
            BrowserOnboardingHeadline("Welcome to Ode")
                .multilineTextAlignment(.center)
            BrowserOnboardingBodyText(
                "A Mac browser with one Command Bar for everything and tabs that stay in order."
            )
            .padding(.top, OdeSpacing.medium)
            Text("No account · No AI unless you turn it on · Free and open source")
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
            BrowserOnboardingWelcomeIllustration()
                .frame(maxWidth: 320)
                .padding(.top, OdeSpacing.section)
        }
    }

    // MARK: - Actions - Navigation

    private func performAction() {
        guard !action.waitsOnCloud else { return }
        if action.opensOde {
            openOde()
        } else {
            continueSetup()
        }
    }
}
