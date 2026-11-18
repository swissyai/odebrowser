import SwiftUI

struct BrowserCommandPaletteResultRow: View {
    let model: BrowserCommandPaletteModel
    let item: BrowserCommandPaletteItem
    /// The row names its kind at its end, as the blended layout shows it.
    var namesKind = false

    @Environment(\.browserInteractionCapabilities) private var capabilities
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var isSelected: Bool { model.selectedResultIndex == item.index }

    var body: some View {
        if capabilities.supportsTouch, horizontalSizeClass == .compact {
            rowButton.accessibilityLabel(compactAccessibilityLabel)
        } else {
            rowButton
        }
    }

    private var compactAccessibilityLabel: Text {
        let detail = BrowserCommandPaletteRowLabel.detail(for: item.row)
        var label = Text(verbatim: item.row.title)
        if !detail.isEmpty { label = label + Text(verbatim: ", \(detail)") }
        if let action = item.row.kind.action { label = label + Text(verbatim: ", ") + Text(action) }
        if isSelected, let opening = model.selectedOpening.title {
            label = label + Text(verbatim: ", ") + Text(opening)
        }
        return label
    }

    private var rowButton: some View {
        Button {
            model.activate(item.row)
        } label: {
            BrowserCommandPaletteRowContent(
                model: model, row: item.row, isSelected: isSelected, namesKind: namesKind, prioritizesLabel: true)
        }
        .buttonStyle(
            BrowserCommandPaletteRowButtonStyle(
                isSelected: isSelected
            )
        )
        .accessibilityValue(model.engineBadge(for: item.row).map { Text($0.pageDescription) } ?? Text(verbatim: ""))
        .accessibilityHint(item.row.reason.map { Text($0.text) } ?? Text(verbatim: ""))
        .accessibilityIdentifier("command-palette-result-\(item.index)")
        .browserCommandPaletteHoverSelection(model: model, index: item.index)
    }
}

/// A row's icon, line and end, as the leading row and the listed rows show
/// them. A row going back to what played keeps how far in it stands: short
/// of room, it gives up the Shift-Return hint first, then the site, and its
/// title shortens instead.
struct BrowserCommandPaletteRowContent: View {
    let model: BrowserCommandPaletteModel
    let row: PaletteRow
    let isSelected: Bool
    var namesKind = false
    var showsDetail = true
    /// Whether the line keeps its room ahead of the row's end.
    var prioritizesLabel = false

    var body: some View {
        if showsDetail, let short = BrowserCommandPaletteRowLabel.shortDetail(for: row) {
            let detail = BrowserCommandPaletteRowLabel.detail(for: row)
            ViewThatFits(in: .horizontal) {
                line(keptDetail: detail, showsShiftReturnHint: true)
                line(keptDetail: detail, showsShiftReturnHint: false)
                line(keptDetail: short, showsShiftReturnHint: false)
            }
        } else {
            line(keptDetail: nil, showsShiftReturnHint: true)
        }
    }

    private func line(keptDetail: String?, showsShiftReturnHint: Bool) -> some View {
        HStack(spacing: BrowserCommandPaletteMetrics.rowSpacing) {
            BrowserCommandPaletteRowIcon(model: model, row: row)

            BrowserCommandPaletteRowLabel(model: model, row: row, showsDetail: showsDetail, keptDetail: keptDetail)
                .layoutPriority(prioritizesLabel ? 1 : 0)

            Spacer(minLength: BrowserCommandPaletteMetrics.rowSpacing)

            BrowserCommandPaletteRowTrailing(
                model: model, row: row, isSelected: isSelected, namesKind: namesKind,
                showsShiftReturnHint: showsShiftReturnHint)
        }
    }
}

#if DEBUG
    #Preview("Tab and command results") {
        let model = BrowserCommandPalettePreviewFixture.model(query: "swift")
        VStack(spacing: 4) {
            BrowserCommandPaletteResultRow(model: model, item: BrowserCommandPalettePreviewFixture.tabItem)
            BrowserCommandPaletteResultRow(model: model, item: BrowserCommandPalettePreviewFixture.commandItem)
        }.padding().frame(width: 600)
    }
#endif
