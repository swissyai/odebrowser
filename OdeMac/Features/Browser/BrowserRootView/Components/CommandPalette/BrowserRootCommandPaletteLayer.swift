import AppKit
import SwiftUI

struct BrowserRootCommandPaletteLayer: View {
    let model: BrowserRootModel
    let shortcuts: BrowserShortcutStore?
    var spaceSettingsPresentation: BrowserSpaceSettingsPresentationState? = nil
    let commandSurfaceNamespace: Namespace.ID
    var contentInsets = EdgeInsets()

    @Environment(\.browserMacWindows) private var windows
    @Environment(\.layoutDirection) private var layoutDirection

    @ViewBuilder
    var body: some View {
        if let mode = model.chrome.commandPaletteMode,
            model.isCommandPaletteShown
        {
            BrowserCommandPalette(
                browser: model.browser,
                space: paletteSpace,
                selectedTabID: model.browser.shownTab?.id,
                initialQuery: model.chrome.initialQuery(for: mode),
                commands: model.paletteRegistry(
                    windows: windows, layoutDirection: layoutDirection, shortcuts: shortcuts,
                    settings: spaceSettingsPresentation),
                selectsQueryOnFocus: model.chrome.selectsQueryOnFocus(for: mode),
                isSourceAvailable: model.isPaletteSourceAvailable,
                selectTab: model.selectPaletteTab,
                openURL: { source, url, opening in
                    model.openPaletteURL(url, mode: mode, from: source, opening: opening, windows: windows)
                },
                dismiss: model.chrome.dismissCommandPalette,
                morphNamespace: commandSurfaceNamespace,
                overlayContentInsets: contentInsets,
                destination: model.emptySelectionPaletteActions,
                openings: BrowserCommandPaletteOpening.all,
                readPasteboard: { NSPasteboard.general.string(forType: .string) }
            )
            .environment(\.browserNativeTabs, model.pages.nativeTabs)
            // The window's own buttons sit in the title bar; a short window's
            // card stays below them.
            .environment(\.browserCommandPaletteMinimumCardTop, BrowserChromeLayout.sidebarTitlebarHeight)
            .id(
                BrowserCommandPalettePresentationIdentity(
                    mode: mode,
                    focusRequest: model.chrome.commandPaletteFocusRequest,
                    space: paletteSpace,
                    source: model.selectedTabAssignment
                )
            )
            .spaceColorRolesAvailable(for: paletteSpace?.settings.look)
            .transition(.browserCommandPaletteOverlay)
            .zIndex(BrowserRootMetrics.commandPaletteZIndex)
        }
    }

    /// The Space the window shows, unless it is being deleted.
    private var paletteSpace: SpaceModel? {
        model.browser.shownSpace
    }
}
