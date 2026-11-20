import SwiftUI

/// A tab row's favicon, in whatever column the shell reserves for it, in the
/// site's own colors whether its page is loaded or not.
struct BrowserSidebarTabFaviconContent: View {
    let tab: TabStateModel
    let favicons: FaviconAssets
    let profileID: UUID
    let metrics: BrowserSidebarTabRowMetrics
    /// Whether the icon carries the row's selection, which is the one state
    /// that earns full-strength ink.
    var isProminent = false
    let iconScale: Double

    @Environment(\.tabFaviconIsReplaced) private var isReplaced
    @Environment(\.tabFaviconBoundsTarget) private var boundsTarget

    var body: some View {
        TabStateFaviconView(
            tab: tab, favicons: favicons, profileID: profileID,
            size: TabFaviconMetrics.defaultSize * BrowserSidebarDensity(iconScale).scale
        )
        .opacity(isReplaced ? 0 : 1)
        .overlay(alignment: .bottomTrailing) {
            TabEngineBadge(tabID: tab.id, scale: BrowserSidebarDensity(iconScale).scale)
        }
        .background {
            if let boundsTarget {
                Color.clear
                    .onGeometryChange(for: CGRect.self) { proxy in
                        proxy.frame(in: TabFaviconCoordinateSpace.space)
                    } action: { frame in
                        if boundsTarget.rect != frame {
                            boundsTarget.rect = frame
                        }
                    }
                    .onDisappear { boundsTarget.rect = nil }
            }
        }
        .modifier(BrowserSidebarTabFaviconColumn(slot: metrics.faviconSlot))
        .foregroundStyle(isProminent ? .primary : .secondary)
    }
}

/// Holds the favicon in a fixed column and sizes the symbol a tab falls back
/// to, where the shell asks for one.
private struct BrowserSidebarTabFaviconColumn: ViewModifier {
    let slot: BrowserSidebarTabFaviconSlot?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let slot {
            content
                .font(.system(size: slot.glyphSize, weight: slot.glyphWeight))
                .frame(width: slot.width)
        } else {
            content
        }
    }
}
