import SwiftUI

/// Whether history remembers what pages played, which the Command Bar offers
/// to continue: one switch for every Space. Turning it off deletes what was
/// kept.
struct BrowserMediaMemorySettingsSection: View {
    @Bindable private var appPreferences = BrowserAppPreferenceStore.shared

    var body: some View {
        Section {
            Toggle("Remember what was playing", isOn: $appPreferences.remembersMedia)
                .accessibilityIdentifier("privacy-remembers-media")
        } footer: {
            OdeFormFootnote(
                "History keeps what each page played and where you stopped, in every Space, on this Mac only; turning this off deletes it."
            )
        }
    }
}
