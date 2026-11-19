import SwiftUI

/// Setup's first step, which no longer introduces Ode: the welcome is now the
/// walkthrough in the browser window, which starts with "Press ⌘T". This step
/// only waits while iCloud is checked for an existing setup, with the offer to
/// set up without it, then goes on by itself: to Import when this Mac is set
/// up afresh, or into Ode when iCloud already holds its setup.
struct BrowserOnboardingWelcomePage: View {
    // MARK: - Variables

    let action: BrowserOnboardingWelcomeAction
    let continueSetup: () -> Void
    let setUpWithoutCloud: () -> Void
    let openOde: () -> Void

    // MARK: - Actions - Presentation

    var body: some View {
        VStack {
            if action.waits {
                BrowserOnboardingWelcomeCallToAction(action: action, perform: {}, setUpWithoutCloud: setUpWithoutCloud)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, BrowserOnboardingStageMetrics.inset)
        .onChange(of: action, initial: true) { _, action in
            guard !action.waits else { return }
            if action.opensOde {
                openOde()
            } else {
                continueSetup()
            }
        }
    }
}
