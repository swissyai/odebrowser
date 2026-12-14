import SwiftUI

/// The site's Boost in its site controls: a way back into editing it, and a
/// switch that turns it on or off.
struct BrowserSiteBoostRow: View {
    let boost: BrowserBoostSession
    let dismiss: () -> Void

    var body: some View {
        if let kept = boost.kept {
            HStack(spacing: OdeSpacing.small) {
                Label("Style", systemImage: kept.isEnabled ? "paintbrush.fill" : "paintbrush")
                Spacer(minLength: OdeSpacing.small)
                if boost.hasUnapprovedCustomScript {
                    Button("Show Code") {
                        dismiss()
                        Task { @MainActor in
                            await Task.yield()
                            boost.presentScriptApproval()
                        }
                    }
                    .buttonStyle(.odeTertiary)
                    .controlSize(.small)
                    .accessibilityLabel("Show Custom JavaScript Code")
                    .accessibilityIdentifier("site-boost-show-code")
                }
                Button("Edit") {
                    dismiss()
                    Task { @MainActor in
                        await Task.yield()
                        boost.beginEditing()
                    }
                }
                .buttonStyle(.odeTertiary)
                .controlSize(.small)
                .accessibilityLabel("Edit Style")
                .accessibilityIdentifier("site-boost-edit")
                Toggle(isOn: Binding(get: { kept.isEnabled }, set: { boost.setEnabled($0) })) {
                    Text("Style")
                }
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
                .accessibilityIdentifier("site-boost-enabled")
            }
        }
    }
}
