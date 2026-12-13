import SwiftUI

/// Controls whether copying or sharing links strips tracking parameters across
/// Spaces.
struct BrowserCleanCopiedLinksSettingsSection: View {
    // MARK: - Variables

    @Bindable private var appPreferences = BrowserAppPreferenceStore.shared

    var body: some View {
        Section {
            Toggle("Clean copied links", isOn: $appPreferences.cleanCopiedLinks)
                .accessibilityIdentifier("privacy-clean-copied-links")
                .settingsSearchTarget(.cleanCopiedLinks)
        } footer: {
            OdeFormFootnote(
                "Removes tracking parameters such as utm_source and fbclid when you copy or share a link."
            )
        }
    }
}
