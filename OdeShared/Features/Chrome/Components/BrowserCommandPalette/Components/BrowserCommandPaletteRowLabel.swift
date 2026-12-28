import SwiftUI

/// A row's one line: its title, then an em dash and what follows it in
/// secondary text, the domain for a row that opens a page, the site and how
/// far in it stands for one that goes back to what a page played, and, when
/// the person asked to see why results appear, the reason the palette ranked
/// it there. A suggestion's title sets what it adds to the typed text in bold,
/// and a tab's or page's title the parts that match it. The title keeps its
/// room and the rest truncates first, except `keptDetail`, which stays whole
/// while the title shortens. The search with the person's default engine
/// shows what was typed and nothing else; VoiceOver still names the engine.
struct BrowserCommandPaletteRowLabel: View {
    let model: BrowserCommandPaletteModel
    let row: PaletteRow
    var showsDetail = true
    /// What follows the title in place of the row's own detail, kept whole.
    var keptDetail: String? = nil

    var body: some View {
        let reason = showsDetail && model.preferences.showsReasons ? row.reason : nil
        if row.searchesDefault {
            Text(verbatim: Self.shownTitle(for: row))
                .font(BrowserCommandPaletteMetrics.rowTitleFont)
                .lineLimit(1)
                .accessibilityLabel(Text(verbatim: "\(row.title), \(row.subtitle)"))
        } else if let keptDetail {
            HStack(spacing: OdeSpacing.extraSmall) {
                title.layoutPriority(-1)
                details(keptDetail, reason: reason).fixedSize(horizontal: true, vertical: false)
            }
            .lineLimit(1)
        } else {
            let detail = showsDetail ? Self.detail(for: row) : ""
            // A title too long for the line keeps it alone, rather than leave a
            // dash with nothing after it.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: OdeSpacing.extraSmall) {
                    title
                    if !detail.isEmpty || reason != nil {
                        details(detail, reason: reason)
                    }
                }
                title
            }
            .lineLimit(1)
        }
    }

    /// The dash and `detail`, then `reason` when there is one.
    private func details(_ detail: String, reason: PaletteReason?) -> some View {
        HStack(spacing: OdeSpacing.extraSmall) {
            if !detail.isEmpty {
                Text(verbatim: "— \(detail)")
            }
            if let reason {
                if !detail.isEmpty { Text(verbatim: "·") }
                Text(reason.text)
            }
        }
        .font(BrowserCommandPaletteMetrics.rowDetailFont)
        .foregroundStyle(.paletteDetail)
    }

    /// What a row shows as its title: what was typed, for the search with the
    /// person's default engine, else its title.
    static func shownTitle(for row: PaletteRow) -> String {
        row.searchesDefault ? row.subtitle : row.title
    }

    /// What a row going back to what played keeps when its whole detail does
    /// not fit: how far in it stands, or when it last played, without the
    /// site; nil for any other row.
    static func shortDetail(for row: PaletteRow) -> String? {
        guard row.continuesMedia, let separator = row.subtitle.range(of: " · ") else { return nil }
        return String(row.subtitle[separator.upperBound...])
    }

    @ViewBuilder
    private var title: some View {
        if let emphasized = BrowserCommandPaletteEmphasis.title(of: row) {
            Text(emphasized)
                .font(BrowserCommandPaletteMetrics.rowDetailFont)
        } else {
            Text(verbatim: row.title)
                .font(BrowserCommandPaletteMetrics.rowTitleFont)
        }
    }

    /// What follows a row's title: for one that goes back to what a page
    /// played, its subtitle, the site and how far in it stands or when it last
    /// played; else the domain of the page it opens, without `www.`, else its
    /// subtitle, which for a tab is its page's host and for a search what is
    /// searched; nothing when the title already says it, as
    /// "Open youtube.com" does, or for a suggestion, whose engine the search
    /// above it already names.
    static func detail(for row: PaletteRow) -> String {
        guard row.kind != .searchSuggestion else { return "" }
        let detail =
            if row.continuesMedia || row.keepsDetail {
                row.subtitle
            } else if row.provider == nil, let address = row.address, let host = URL(string: address)?.host(),
                !host.isEmpty
            {
                domain(host)
            } else if row.tabID != nil || row.kind == .archivedTab {
                domain(row.subtitle)
            } else {
                row.subtitle
            }
        return row.title.localizedCaseInsensitiveContains(detail) ? "" : detail
    }

    private static func domain(_ host: String) -> String {
        host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}
