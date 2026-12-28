import SwiftUI

/// Expandable Replace row rendered below the Find row when Find and Replace is
/// active on desktop.
struct BrowserFindReplaceRow: View {
    // MARK: - Variables

    let replacement: Binding<String>
    let queryIsEmpty: Bool
    let feedback: BrowserFindReplaceOutcome?
    let metrics: BrowserFindBarMetrics
    var focusedField: FocusState<BrowserFindBarField?>.Binding
    let replaceNext: () -> Void
    let replaceAll: () -> Void

    var body: some View {
        HStack(spacing: metrics.itemSpacing) {
            TextField("Replace with", text: replacement)
                .textFieldStyle(.plain)
                .focused(focusedField, equals: .replacement)
                .frame(width: metrics.queryWidth)
                .onSubmit {
                    guard !queryIsEmpty else { return }
                    replaceNext()
                }
                .accessibilityIdentifier("replace-field")

            if let feedback {
                Text(feedback.statusLabel)
                    .font(.caption)
                    .foregroundStyle(feedback.isFailure ? OdeColor.danger : .secondary)
                    .frame(minWidth: metrics.matchStatusWidth, alignment: .trailing)
                    .accessibilityIdentifier("find-replace-result")
            } else {
                Spacer(minLength: metrics.matchStatusWidth)
            }

            Button("Replace", action: replaceNext)
                .font(.caption.weight(.medium))
                .padding(.horizontal, OdeSpacing.small)
                .padding(.vertical, OdeSpacing.extraExtraSmall)
                .buttonStyle(OdeChromeButtonStyle(controlSize: nil, showsRestingFill: true))
                .disabled(queryIsEmpty)
                .accessibilityIdentifier("find-replace-next")

            Button("All", action: replaceAll)
                .font(.caption.weight(.medium))
                .padding(.horizontal, OdeSpacing.small)
                .padding(.vertical, OdeSpacing.extraExtraSmall)
                .buttonStyle(OdeChromeButtonStyle(controlSize: nil, showsRestingFill: true))
                .disabled(queryIsEmpty)
                .accessibilityIdentifier("find-replace-all")
        }
        .padding(.leading, metrics.leadingPadding)
        .padding(.trailing, metrics.trailingPadding)
        .modifier(
            BrowserFindBarBand(
                height: metrics.barHeight,
                growsWithContent: metrics.growsWithContent
            )
        )
    }
}
