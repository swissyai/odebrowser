import SwiftUI

/// The same title and favicon in the list and in the travelling component.
/// Keeping the native Label layout also preserves its baseline and icon gap.
struct BrowserSidebarTabLabelContent: View {
    let tab: TabStateModel
    let favicons: FaviconAssets
    let profileID: UUID
    let isSelected: Bool
    let isLoaded: Bool
    let metrics: BrowserSidebarTabRowMetrics
    var leadingInset: CGFloat = 0
    var restoreSavedLocation: (() -> Void)?
    var faviconPrimaryClick: (() -> Void)?
    var titleOpacity = 1.0
    var iconOffset: CGFloat = 0
    @Environment(\.browserInteractionCapabilities) private var capabilities
    /// The core whose page states name a tab whose page failed to load. None
    /// where no window supplies one, such as a drag preview.
    @Environment(OdeCore.self) private var core: OdeCore?
    let textScale: Double

    /// An unloaded tab's title takes the secondary role rather than fading,
    /// so it keeps the role's contrast on every Space's ground; its site icon
    /// keeps its own colors.
    private var titleStyle: AnyShapeStyle {
        !isLoaded && BrowserDeviceAppearanceStore.shared.tabs.dimsUnloadedTabs
            ? AnyShapeStyle(SpaceRoleStyle.secondaryText) : AnyShapeStyle(.primary)
    }

    var body: some View {
        Label {
            Text(tab.shownTitle(in: isLoaded ? core?.state : nil))
                .modifier(BrowserSidebarDensityFont(scale: textScale, supportsTouch: capabilities.supportsTouch))
                .foregroundStyle(titleStyle)
                .lineLimit(1)
                .opacity(titleOpacity)
        } icon: {
            HStack(spacing: 3) {
                BrowserTabLoadingIcon(size: metrics.faviconSlot?.glyphSize ?? 16) {
                    BrowserSidebarTabFaviconContent(
                        tab: tab, favicons: favicons, profileID: profileID, metrics: metrics,
                        isProminent: isSelected,
                        iconScale: textScale
                    )
                }
                #if os(macOS)
                    .simultaneousGesture(
                        TapGesture().onEnded { faviconPrimaryClick?() },
                        including: faviconPrimaryClick == nil ? .none : .all
                    )
                #endif
                if tab.placement == .saved, tab.isAwayFromSavedAddress, let restoreSavedLocation {
                    BrowserTabSavedLocationIndicator(restore: restoreSavedLocation)
                        .browserTabResidency(isLoaded: isLoaded)
                }
            }
            .offset(x: iconOffset)
        }
        .padding(.leading, leadingInset)
        .frame(maxWidth: .infinity, maxHeight: metrics.fillsRowHeight ? .infinity : nil, alignment: .leading)
        .contentShape(.rect)
    }
}
