import SwiftUI

/// The custom JavaScript the person saves for a site, executed only after
/// explicit inspection and local approval on this Mac.
struct BrowserBoostScriptEditor: View {
    // MARK: - Variables

    let boost: BrowserBoostSession
    let showCode: @MainActor () -> Void

    @State private var text = ""
    @FocusState private var isEditing: Bool

    private var savedScript: String {
        boost.draft?.customJs ?? ""
    }

    private var trimmedText: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasUnsavedChanges: Bool {
        text != savedScript
    }

    private var isSavedRevisionApproved: Bool {
        !hasUnsavedChanges && boost.isCurrentScriptApproved
    }

    // MARK: - View

    var body: some View {
        VStack(alignment: .leading, spacing: OdeSpacing.small) {
            editorField
            statusView
            actionRow
        }
        .padding(OdeSpacing.medium)
        .onAppear { text = savedScript }
        .onDisappear { saveDraft() }
    }

    private var editorField: some View {
        TextEditor(text: $text)
            .font(.system(.callout, design: .monospaced))
            .autocorrectionDisabled()
            .scrollContentBackground(.hidden)
            .padding(.vertical, OdeSpacing.small)
            .frame(width: 420, height: 220)
            .focused($isEditing)
            .odeFieldSurface(isFocused: isEditing)
            .accessibilityLabel("Custom JavaScript")
            .accessibilityIdentifier("boost-js-editor")
            .onChange(of: text) { _, value in
                if value.count > SiteBoost.maximumCustomJsLength {
                    text = String(value.prefix(SiteBoost.maximumCustomJsLength))
                }
            }
    }

    @ViewBuilder
    private var statusView: some View {
        if trimmedText.isEmpty {
            Text("Runs on this site in this Space only after you inspect and allow it on this Mac.")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else if isSavedRevisionApproved {
            Label {
                Text("Allowed on this Mac.")
            } icon: {
                Image(systemName: "checkmark.shield.fill")
                    .foregroundStyle(OdeStatusTone.success.color)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        } else {
            Label {
                Text("Blocked until you inspect and allow this revision on this Mac.")
            } icon: {
                Image(systemName: "exclamationmark.shield")
                    .foregroundStyle(OdeStatusTone.warning.color)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private var actionRow: some View {
        HStack(spacing: OdeSpacing.small) {
            Button("Clear") { clearDraft() }
                .buttonStyle(.odeTertiary)
                .controlSize(.small)
                .disabled(text.isEmpty)
            Spacer()
            if isSavedRevisionApproved {
                Button("Revoke", role: .destructive) { revokeApproval() }
                    .buttonStyle(.odeSecondary)
                    .controlSize(.small)
            }
            Button("Save") { saveDraft() }
                .buttonStyle(OdeButtonStyle(role: trimmedText.isEmpty ? .primary : .secondary))
                .controlSize(.small)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!hasUnsavedChanges)
                .accessibilityIdentifier("boost-js-save")
            if !trimmedText.isEmpty {
                Button("Show Code") { openReview() }
                    .buttonStyle(.odePrimary)
                    .controlSize(.small)
                    .accessibilityIdentifier("boost-js-editor-show-code")
            }
        }
    }

    // MARK: - Actions - Editing

    private func saveDraft() {
        guard text != savedScript else { return }
        let script = text
        boost.change { $0.customJs = script }
    }

    private func clearDraft() {
        text = ""
        saveDraft()
    }

    private func openReview() {
        saveDraft()
        showCode()
    }

    private func revokeApproval() {
        boost.revokeCurrentScriptApproval()
        BrowserNoticeCenter.shared.post(
            BrowserNotice(
                message: String(localized: "Custom JavaScript Revoked"),
                systemImage: "shield.slash"
            )
        )
    }
}
