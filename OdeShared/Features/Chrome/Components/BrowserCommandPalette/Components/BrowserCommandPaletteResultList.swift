import SwiftUI

/// Where each result row ends, measured from the top of the rows, so a list
/// that scrolls can end at a row rather than through one.
struct BrowserCommandPaletteRowBottoms: PreferenceKey {
    static let space = "command-palette-rows"
    static let defaultValue: [CGFloat] = []

    static func reduce(value: inout [CGFloat], nextValue: () -> [CGFloat]) {
        value += nextValue()
    }
}

/// The results, as tall as their rows up to `maximumResultAreaHeight`, past
/// which they scroll, ending at the last row that fits whole so the next one
/// waits wholly out of view rather than sliced at the edge. Until the rows
/// are measured, the height is reckoned from the row metrics, so the first
/// frame already has its rows.
struct BrowserCommandPaletteResultList: View {
    // MARK: - Variables

    let model: BrowserCommandPaletteModel
    let maximumResultAreaHeight: CGFloat
    /// The results run upward from the field below them: the last group on
    /// top and each group's rows from the bottom, so the best match sits
    /// nearest the field, and the list starts scrolled to the bottom.
    var listsUpward = false

    /// The rows' own height as laid out, which text size and platform make
    /// taller or shorter than the metrics estimate.
    @State private var contentHeight: CGFloat?
    @State private var rowBottoms: [CGFloat] = []

    /// The rows' height, at most `maximumResultAreaHeight`, past which they
    /// scroll.
    private var resultAreaHeight: CGFloat {
        let estimate = BrowserCommandPaletteLayout.resultAreaHeight(
            groups: model.groups.map { ($0.section.title != nil, $0.items.count) },
            maximumHeight: .infinity
        )
        let height = contentHeight ?? estimate
        let maximum = max(0, maximumResultAreaHeight)
        // A list that starts at its bottom keeps its best row by the field.
        guard height > maximum, !listsUpward else { return min(height, maximum) }
        let ends = rowBottoms.map { $0 + BrowserCommandPaletteMetrics.resultContentPadding }
        return ends.filter { $0 <= maximum }.max() ?? maximum
    }

    // MARK: - Actions - Presentation

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(
                    alignment: .leading,
                    spacing: BrowserCommandPaletteMetrics.resultGroupSpacing
                ) {
                    ForEach(listsUpward ? model.groups.reversed() : model.groups) { group in
                        BrowserCommandPaletteResultGroupView(
                            model: model,
                            group: group,
                            listsUpward: listsUpward
                        )
                    }
                }
                .padding(BrowserCommandPaletteMetrics.resultContentPadding)
                .coordinateSpace(.named(BrowserCommandPaletteRowBottoms.space))
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.height
                } action: {
                    contentHeight = $0
                }
                .onPreferenceChange(BrowserCommandPaletteRowBottoms.self) { rowBottoms = $0 }
            }
            .defaultScrollAnchor(listsUpward ? .bottom : .top)
            // The scroll bar stays clear of the card's rounded corners.
            .contentMargins(.vertical, BrowserCommandPaletteMetrics.resultContentPadding, for: .scrollIndicators)
            .frame(height: resultAreaHeight)
            .clipped()
            .onChange(of: model.keyboardSelectionRevision) { _, _ in
                revealSelection(using: reader)
            }
            .onChange(of: model.resultSetRevision) { _, _ in
                revealSelection(using: reader)
            }
        }
    }

    private func revealSelection(using reader: ScrollViewProxy) {
        guard model.items.indices.contains(model.selectedResultIndex) else { return }
        // A nil anchor moves only as far as needed to reveal the row. Hover
        // selection deliberately does not initiate scrolling under the pointer.
        reader.scrollTo(model.items[model.selectedResultIndex].id)
    }
}
