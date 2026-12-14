import SwiftUI

/// Warns when an enabled Boost holds unapproved custom JavaScript and offers
/// a direct path to inspect the code before allowing it on this Mac.
struct BrowserBoostScriptApprovalBanner: View {
    // MARK: - Variables

    let boost: BrowserBoostSession

    // MARK: - View

    var body: some View {
        if let shown = boost.shown {
            BrowserPageToolbarSurface(
                label: "Custom JavaScript Review",
                identifier: "page-boost-js-banner"
            ) {
                HStack(spacing: OdeSpacing.small) {
                    Image(systemName: "exclamationmark.shield")
                        .font(.system(size: BrowserBoostBarLabel.symbolSize, weight: .semibold))
                        .foregroundStyle(OdeStatusTone.warning.color)
                        .accessibilityHidden(true)
                    Text("Custom JavaScript for \(shown.site) is blocked until allowed on this Mac.")
                        .font(.callout)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: OdeSpacing.small)
                    Button("Show Code") {
                        boost.presentScriptApproval()
                    }
                    .buttonStyle(.odePrimary)
                    .controlSize(.small)
                    .accessibilityIdentifier("boost-js-show-code")
                    Button {
                        boost.dismissUnapprovedScriptBanner()
                    } label: {
                        Image(systemName: "xmark")
                            .frame(width: 24, height: 24)
                            .contentShape(.rect)
                    }
                    .buttonStyle(OdeChromeButtonStyle(controlSize: nil, cornerRadius: OdeCornerScale.control))
                    .help("Dismiss")
                    .accessibilityLabel("Dismiss")
                    .accessibilityIdentifier("boost-js-banner-dismiss")
                }
            } background: {
                OdeSurfaceLayer(shape: Rectangle())
            }
        }
    }
}
