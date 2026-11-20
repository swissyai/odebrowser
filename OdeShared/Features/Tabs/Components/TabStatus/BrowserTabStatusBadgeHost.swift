import SwiftUI

// MARK: - Types

/// Shared coordinate space between a row or tile's ``BrowserTabStatusBadgeHost``
/// and the favicon view inside it, so bounds are read only for tabs that
/// actually wear a status badge.
enum TabFaviconCoordinateSpace {
    nonisolated static let name = "crest.tab.favicon-bounds"
    nonisolated static var space: NamedCoordinateSpace { .named(name) }
}

/// Holds the measured favicon frame in ``TabFaviconCoordinateSpace/space`` for
/// a tab row or pinned tile that currently presents a status badge.
@Observable
@MainActor
final class TabFaviconBoundsTarget {
    var rect: CGRect?
}

extension EnvironmentValues {
    /// Target that records the favicon's frame when a row or tile currently
    /// displays a status badge that depends on the favicon's bounds; nil for
    /// idle tabs so they incur zero geometry tracking.
    @Entry var tabFaviconBoundsTarget: TabFaviconBoundsTarget? = nil

    /// Whether a status badge has taken the corner a tab's favicon gives its
    /// engine badge, so the engine badge steps aside.
    @Entry var tabFaviconBadgeIsTaken = false

    /// Whether a status shows in place of a tab's favicon, so the favicon
    /// steps aside.
    @Entry var tabFaviconIsReplaced = false
}

/// Shows the first status a tab's page is in, in the order the statuses list
/// them, as the person chose: beside the tab's favicon where its `anchor`
/// puts it, or in place of the favicon itself. Either way it sits above the
/// row's or tile's gestures, menu and accessibility, so pressing it only does
/// what it says: a quick second press never restores a saved page, and a
/// middle click never unloads the tab.
struct BrowserTabStatusBadgeHost: ViewModifier {
    // MARK: - Variables

    /// The tab's page, where the host can read it.
    let tab: BrowserTabStatusSource?

    /// Where the badge hangs when it sits beside the favicon.
    var anchor = BrowserTabStatusBadgeAnchor.favicon

    @State private var boundsTarget = TabFaviconBoundsTarget()

    private var iconScale: Double { BrowserDeviceAppearanceStore.shared.tabScale }

    func body(content: Content) -> some View {
        let mark = tab.flatMap { BrowserTabStatus.marks(of: $0).first }
        let replacesIcon = BrowserDeviceAppearanceStore.shared.tabs.statusStyle == .icon
        let needsIconBounds = mark != nil && (replacesIcon || anchor.takesFaviconCorner)
        content
            .coordinateSpace(TabFaviconCoordinateSpace.space)
            .environment(\.tabFaviconBoundsTarget, needsIconBounds ? boundsTarget : nil)
            .environment(\.tabFaviconBadgeIsTaken, mark != nil && !replacesIcon && anchor.takesFaviconCorner)
            .environment(\.tabFaviconIsReplaced, mark != nil && replacesIcon)
            .overlay {
                if let mark, let tab {
                    BrowserTabStatusBadgeOverlay(
                        mark: mark,
                        tab: tab,
                        anchor: anchor,
                        iconScale: iconScale,
                        replacesIcon: replacesIcon,
                        boundsTarget: boundsTarget
                    )
                }
            }
    }
}

private struct BrowserTabStatusBadgeOverlay: View {
    let mark: BrowserTabStatusMark
    let tab: BrowserTabStatusSource
    let anchor: BrowserTabStatusBadgeAnchor
    let iconScale: Double
    let replacesIcon: Bool
    let boundsTarget: TabFaviconBoundsTarget

    var body: some View {
        GeometryReader { proxy in
            let scale = BrowserSidebarDensity(iconScale).scale
            if replacesIcon {
                if let icon = boundsTarget.rect {
                    BrowserTabStatusBadge(mark: mark, tab: tab, diameter: min(icon.width, icon.height))
                        .position(x: icon.midX, y: icon.midY)
                }
            } else if anchor.takesFaviconCorner {
                if let icon = boundsTarget.rect {
                    let diameter = BrowserTabStatusBadge.diameter * scale
                    BrowserTabStatusBadge(mark: mark, tab: tab, diameter: diameter)
                        .position(
                            anchor.center(
                                icon, proxy.size, diameter, scale, BrowserSidebarMetrics.layerCornerRadius()))
                }
            } else {
                let diameter = BrowserTabStatusBadge.diameter * scale
                BrowserTabStatusBadge(mark: mark, tab: tab, diameter: diameter)
                    .position(
                        anchor.center(
                            .zero, proxy.size, diameter, scale, BrowserSidebarMetrics.layerCornerRadius()))
            }
        }
    }
}
