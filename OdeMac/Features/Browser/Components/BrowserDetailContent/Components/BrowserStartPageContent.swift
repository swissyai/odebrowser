import AppKit
import SwiftUI

struct BrowserStartPageContent: View {
    /// The tab this start page belongs to.
    ///
    /// Split View renders one of these per card, so the surface can no longer
    /// assume it is speaking for the selected tab. Every action still routes
    /// through `BrowserStore.isPaletteSourceAvailable`, which answers "unavailable"
    /// for a card that is not the focused one — an unfocused start page reads
    /// but does not act until a click makes it the focused card.
    let tab: TabStateModel?
    let space: SpaceModel?
    let browser: BrowserStore
    let pages: BrowserPagePool
    let spaceAccess: BrowserSpaceAccessController
    let tabPromotionNamespace: Namespace.ID
    /// The window's chrome: it focuses the page's own palette, or opens the
    /// one over the window where the page is too small for its own.
    let chrome: BrowserChromeState
    /// The window's commands, which the page's palette offers once what is
    /// typed matches one. They run exactly as they do from the overlay.
    let makeCommands: @MainActor () -> BrowserCommandPaletteCommandRegistry

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Whether the page leaves its own palette room to read.
    @State private var fitsCommandBar = true
    /// What the page's palette holds, kept without redrawing the page on
    /// each keystroke, for handing to the palette over the window when the
    /// page shrinks.
    @State private var typing = Typing()
    /// Counts the drafts the page has let go of, each of which leaves its
    /// palette empty again.
    @State private var handoffs = 0

    var body: some View {
        if let space {
            BrowserStartPage(
                browser: browser,
                space: space,
                isPrivateBrowsing: browser.isPrivateBrowsing,
                selectedTabID: tab?.id,
                isSourceAvailable: isSourceAvailable,
                selectTab: selectStartPageTab,
                openURL: openStartPageURL,
                isCommandPaletteObscured: chrome.isCommandPalettePresented,
                layout: .macOSPage,
                focusRequest: isShown ? chrome.startPageFocusRequest : nil,
                // Each palette the page makes starts empty; this only follows it.
                query: Binding(get: { "" }, set: { typing.draft = $0 }),
                promotion: tab.map { tab in
                    BrowserStartPagePromotion(
                        namespace: tabPromotionNamespace,
                        id: BrowserTabPromotionID.value(for: tab.id)
                    )
                },
                makeCommands: { makeCommands() },
                opensPaletteOverWindow: fitsCommandBar ? nil : { chrome.presentCommandPalette() }
            )
            .id(handoffs)
            .onGeometryChange(for: Bool.self) { proxy in
                Self.fitsCommandBar(in: proxy.size, isPrivateBrowsing: browser.isPrivateBrowsing)
            } action: { fits in
                fitsCommandBarChanged(fits)
            }
            .onChange(of: isShown, initial: true) { _, shown in
                if shown { chrome.startPageCommandBarFits(fitsCommandBar) }
            }
        } else {
            BrowserUnloadedPageSurface()
        }
    }

    /// Whether this page is the one the window shows, whose palette New Tab
    /// focuses.
    private var isShown: Bool {
        space?.id == browser.selectedSpaceID && tab != nil && tab?.id == browser.shownTab?.id
    }

    /// Whether a page of `size` leaves its own palette room to read: the
    /// palette as wide as one grown out of a narrow field, and the page's
    /// column, with a private window's notice, tall enough for the palette's
    /// tallest results. Where it does not, the palette opens over the window,
    /// as over any other tab.
    static func fitsCommandBar(
        in size: CGSize, isPrivateBrowsing: Bool = false, layout: BrowserStartPageLayout = .macOSPage
    ) -> Bool {
        let paletteWidth = min(size.width, layout.maximumWidth) - layout.padding * 2
        var columnHeight =
            layout.padding * 2 + layout.markSize + lineHeight(.largeTitle) + layout.spacing * 2
            + BrowserCommandPaletteMetrics.searchFieldMinimumHeight
            + BrowserCommandPaletteMetrics.maximumResultAreaHeight
        if isPrivateBrowsing {
            // Its heading, then two lines of what the window does not keep.
            columnHeight +=
                layout.spacing + lineHeight(.headline) + layout.privateNoticeSpacing + lineHeight(.callout) * 2
        }
        return paletteWidth >= BrowserCommandPaletteMetrics.minimumReadableWidth && size.height >= columnHeight
    }

    private static func lineHeight(_ style: NSFont.TextStyle) -> CGFloat {
        let font = NSFont.preferredFont(forTextStyle: style)
        return ceil(font.ascender - font.descender + font.leading)
    }

    /// Records the page's room. A page that just became too small keeps no
    /// draft: the one the window shows moves it into the palette over the
    /// window, unless that is already open, and its own palette empties.
    private func fitsCommandBarChanged(_ fits: Bool) {
        fitsCommandBar = fits
        if isShown { chrome.startPageCommandBarFits(fits) }
        guard !fits, !typing.draft.isEmpty else { return }
        if isShown, !chrome.isCommandPalettePresented {
            chrome.presentCommandPalette(continuing: typing.draft)
        }
        typing = Typing()
        handoffs &+= 1
    }

    @MainActor
    private final class Typing {
        var draft = ""
    }

    private func openStartPageURL(
        _ source: BrowserTabRuntimeAssignment,
        _ url: URL
    ) -> Bool {
        return withAnimation(
            OdeMotion.contentNavigation.unlessReducingMotion(reduceMotion)
        ) {
            BrowserStartPageNavigationAction(
                browser: browser,
                pages: pages,
                spaceAccess: spaceAccess
            ).perform(source, url: url)
        }
    }

    private func selectStartPageTab(
        _ source: BrowserTabRuntimeAssignment,
        _ target: BrowserTabRuntimeAssignment
    ) -> Bool {
        guard
            let destination = browser.paletteTarget(target, from: source, accessController: spaceAccess)
        else { return false }
        browser.selectSpace(destination.space.id)
        browser.selectTab(destination.tab.id)
        pages.select()
        return true
    }

    private func isSourceAvailable(
        _ source: BrowserTabRuntimeAssignment
    ) -> Bool {
        browser.isPaletteSourceAvailable(source, accessController: spaceAccess)
    }
}
