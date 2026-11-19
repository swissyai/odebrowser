import SwiftUI

struct BrowserNavigationFailureRetryButton: View {
    let action: () -> Void

    var body: some View {
        Button("Try Again", systemImage: "arrow.clockwise", action: action)
            .spaceAccentButton()
            .controlSize(.large)
            .accessibilityHint("Retries the failed address")
            .accessibilityIdentifier("navigation-failure-retry")
    }
}

#if DEBUG
    #Preview("Component") {
        BrowserNavigationFailureRetryButton(action: {}).padding()
    }
#endif
