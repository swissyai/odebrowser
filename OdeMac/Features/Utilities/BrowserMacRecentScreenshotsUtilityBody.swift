import SwiftUI

/// Hosts the Recent Screenshots utility list on macOS, gating live discovery to
/// times when the Screenshots section is selected, unlocked, visible, and active.
struct BrowserMacRecentScreenshotsUtilityBody: View {
    // MARK: - Variables

    let space: SpaceModel
    let favicons: FaviconAssets
    @Binding var searchText: String
    @Binding var filter: BrowserUtilityListFilter
    let commandSurfaceNamespace: Namespace.ID
    let actions: BrowserUtilityListActions
    let dismissOnBlankSpace: () -> Void
    var searchFocusRequest = 0
    var consumeSearchFocusRequest: @MainActor (Int, BrowserUtilitySurface) -> Bool = { _, _ in false }

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.browserSpaceContentIsLocked) private var isLocked
    @Environment(\.browserSidebarIsVisible) private var sidebarIsVisible
    @Environment(\.sidebarSpaceIsSelected) private var isSelected

    @State private var controller = BrowserMacRecentScreenshotsController()
    @State private var isWindowVisible = true

    private var isDiscoveryActive: Bool {
        isSelected != false && !isLocked && sidebarIsVisible && scenePhase == .active && isWindowVisible
    }

    private var screenshotActions: BrowserUtilityListActions {
        var resolved = actions
        resolved.performScreenshotAction = { screenshot, action in
            controller.perform(action, on: screenshot)
        }
        return resolved
    }

    var body: some View {
        VStack(spacing: 0) {
            BrowserUtilitySearchToolbar(
                surface: .screenshots,
                searchText: $searchText,
                filter: $filter,
                morphNamespace: commandSurfaceNamespace,
                morph: .utilitySearch(spaceID: space.id),
                chooseScreenshotsFolder: { Task { await controller.chooseFolder() } },
                resetScreenshotsFolder: { controller.resetFolder() },
                hasCustomScreenshotsFolder: controller.hasCustomFolder,
                focusRequest: searchFocusRequest,
                consumeFocusRequest: consumeSearchFocusRequest
            )
            .padding(.horizontal, BrowserSidebarMetrics.layerInset)
            .padding(.bottom, OdeSpacing.extraSmall)
            .transition(.opacity.combined(with: .move(edge: .trailing)))

            if controller.folderAccessDeniedURL != nil, controller.screenshots.isEmpty {
                folderAccessRecoveryView
            } else {
                if controller.folderAccessDeniedURL != nil {
                    folderAccessBanner
                }
                BrowserUtilityListContent(
                    surface: .screenshots,
                    space: space,
                    downloads: [],
                    screenshots: controller.screenshots,
                    searchText: searchText,
                    filter: filter,
                    actions: screenshotActions,
                    dismissOnBlankSpace: dismissOnBlankSpace,
                    favicons: favicons
                )
            }
        }
        .background {
            BrowserMacWindowVisibilityObserver { isWindowVisible = $0 }
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .onChange(of: isDiscoveryActive, initial: true) { _, active in
            controller.setActive(active)
        }
        .onChange(of: isLocked, initial: true) { _, locked in
            if locked { controller.clearForLockedSpace() }
        }
        .onDisappear {
            controller.stop()
        }
    }

    // MARK: - Actions - Recovery

    private var folderAccessRecoveryView: some View {
        VStack(spacing: OdeSpacing.small) {
            Image(systemName: "folder.badge.questionmark")
                .font(.title2)
                .foregroundStyle(SpaceRoleStyle.accentText)
                .accessibilityHidden(true)
                .padding(.bottom, OdeSpacing.extraSmall)
            Text(String(localized: "Allow folder access"))
                .font(.headline)
                .foregroundStyle(SpaceRoleStyle.text)
            Text(
                String(
                    localized:
                        "Allow Ode to read \(controller.targetFolderName) to list screenshots stored there."
                )
            )
            .font(.callout)
            .foregroundStyle(SpaceRoleStyle.secondaryText)
            .fixedSize(horizontal: false, vertical: true)

            Button(String(localized: "Choose Screenshots Folder…")) {
                Task { await controller.chooseFolder() }
            }
            .buttonStyle(.bordered)
            .padding(.top, OdeSpacing.extraSmall)
        }
        .multilineTextAlignment(.center)
        .padding(OdeSpacing.large)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .contentShape(.rect)
        .onTapGesture {
            dismissOnBlankSpace()
        }
    }

    private var folderAccessBanner: some View {
        HStack(spacing: OdeSpacing.small) {
            Image(systemName: "folder.badge.questionmark")
                .foregroundStyle(SpaceRoleStyle.secondaryText)
                .accessibilityHidden(true)
            Text(String(localized: "Access to \(controller.targetFolderName) is needed to scan it directly."))
                .font(.caption)
                .foregroundStyle(SpaceRoleStyle.secondaryText)
                .lineLimit(2)
            Spacer(minLength: 0)
            Button(String(localized: "Choose Folder…")) {
                Task { await controller.chooseFolder() }
            }
            .buttonStyle(OdeChromeButtonStyle(controlSize: nil))
            .font(.caption.weight(.medium))
        }
        .padding(.horizontal, BrowserSidebarMetrics.layerInset)
        .padding(.vertical, OdeSpacing.extraSmall)
    }
}
