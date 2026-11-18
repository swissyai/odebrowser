import SwiftUI

/// Whether history remembers what pages played, which the Command Bar offers
/// to continue: one switch for the whole app, in Privacy beside what macOS
/// lets Ode reach. Turning it off deletes what was kept.
struct BrowserMediaMemorySettingsSection: View {
    @Bindable private var appPreferences = BrowserAppPreferenceStore.shared

    var body: some View {
        Section {
            Toggle("Remember what was playing", isOn: $appPreferences.remembersMedia)
                .accessibilityIdentifier("privacy-remembers-media")
                .settingsSearchTarget(.rememberMedia)
        } footer: {
            OdeFormFootnote(
                "Ode keeps what a page played and where you stopped, with your history on this Mac. Turning this off deletes what was kept."
            )
        }
    }
}
