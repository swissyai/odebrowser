import SwiftUI

struct BrowserCommandPaletteResultRows: View {
    let model: BrowserCommandPaletteModel
    let group: BrowserCommandPaletteGroup
    /// The rows run from the bottom, the first nearest the field below.
    var listsUpward = false

    var body: some View {
        ForEach(listsUpward ? group.items.reversed() : group.items) { item in
            row(item)
                .id(item.id)
                .background {
                    GeometryReader { proxy in
                        Color.clear.preference(
                            key: BrowserCommandPaletteRowBottoms.self,
                            value: [proxy.frame(in: .named(BrowserCommandPaletteRowBottoms.space)).maxY])
                    }
                }
        }
    }

    @ViewBuilder
    private func row(_ item: BrowserCommandPaletteItem) -> some View {
        if let card = item.row.answer, model.expandsAnswer(item) {
            BrowserCommandPaletteAnswerCard(model: model, item: item, card: card)
        } else if let card = item.row.card {
            BrowserCommandPaletteFactCard(model: model, item: item, card: card)
        } else if item.row.kind.isPrimary || group.section == .topHit {
            BrowserCommandPaletteIntentRow(model: model, item: item)
        } else {
            BrowserCommandPaletteResultRow(model: model, item: item, namesKind: group.section == .results)
        }
    }
}
