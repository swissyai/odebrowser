import SwiftUI

/// Explicit inspection and local-only approval sheet for custom Boost
/// JavaScript before Ode ever allows it to execute on this Mac.
struct BrowserBoostScriptApprovalSheet: View {
    // MARK: - Variables

    let boost: BrowserBoostSession

    @Environment(\.dismiss) private var dismiss

    // MARK: - View

    var body: some View {
        if let shown = boost.shown {
            VStack(alignment: .leading, spacing: OdeSpacing.medium) {
                header(for: shown)
                codeViewer(shown.customJs)
                footer(for: shown)
            }
            .padding(OdeSpacing.large)
            .frame(width: 560, height: 420)
        }
    }

    private func header(for shown: SiteBoost) -> some View {
        VStack(alignment: .leading, spacing: OdeSpacing.extraSmall) {
            HStack(spacing: OdeSpacing.small) {
                Image(systemName: boost.isCurrentScriptApproved ? "checkmark.shield.fill" : "exclamationmark.shield")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(
                        boost.isCurrentScriptApproved ? OdeStatusTone.success.color : OdeStatusTone.warning.color
                    )
                    .accessibilityHidden(true)
                Text("Review Custom JavaScript")
                    .font(.title3.weight(.semibold))
            }
            Text(
                "This script will run on \(shown.site) in this Space only on this Mac. Any edit, import, or sync requires a new approval."
            )
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func codeViewer(_ script: String) -> some View {
        ScrollView([.vertical, .horizontal]) {
            Text(verbatim: script)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(OdeSpacing.small)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .odeFieldSurface(isFocused: false)
        .accessibilityLabel("Custom JavaScript code")
        .accessibilityIdentifier("boost-js-review-code")
    }

    private func footer(for shown: SiteBoost) -> some View {
        HStack(spacing: OdeSpacing.small) {
            Text("SHA-256: \(BrowserBoostScriptApprovalStore.shortFingerprint(of: shown.customJs))")
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            Spacer()
            if boost.isCurrentScriptApproved {
                Button("Revoke Approval", role: .destructive) {
                    revoke()
                }
                .buttonStyle(.odeSecondary)
                .accessibilityIdentifier("boost-js-revoke")
                Button("Done") {
                    dismiss()
                }
                .buttonStyle(.odePrimary)
                .keyboardShortcut(.defaultAction)
            } else {
                Button("Keep Blocked") {
                    dismiss()
                }
                .buttonStyle(.odeSecondary)
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("boost-js-keep-blocked")
                Button("Allow Script on This Mac") {
                    allow()
                }
                .buttonStyle(.odePrimary)
                .accessibilityIdentifier("boost-js-allow")
            }
        }
    }

    // MARK: - Actions - Approval

    private func allow() {
        boost.approveCurrentScript()
        BrowserNoticeCenter.shared.post(
            BrowserNotice(
                message: String(localized: "Custom JavaScript Allowed on This Mac"),
                systemImage: "checkmark.shield.fill"
            )
        )
        dismiss()
    }

    private func revoke() {
        boost.revokeCurrentScriptApproval()
        BrowserNoticeCenter.shared.post(
            BrowserNotice(
                message: String(localized: "Custom JavaScript Revoked"),
                systemImage: "shield.slash"
            )
        )
        dismiss()
    }
}
