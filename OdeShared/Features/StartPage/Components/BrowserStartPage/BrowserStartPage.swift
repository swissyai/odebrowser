import SwiftUI

/// The surface a tab shows before it has a page.
///
/// Both shells draw the same thing here — the mark, the title, the private
/// browsing notice, and the embedded command palette — so this is that surface
/// once. What a shell wants of its own arrives as data: its
/// ``BrowserStartPageLayout``, the appearance its header reads over Space
/// branding, the focus request its address field raises, the
/// ``BrowserStartPagePromotion`` that grows that field into the palette, and
/// the window's commands.
///
/// The tab is named explicitly rather than read off the Space because Split
/// View renders one of these per card, so the surface cannot assume it is
/// speaking for the selected tab. Every action still routes through
/// `BrowserStore.isPaletteSourceAvailable`, which answers "unavailable" for a card
/// that is not the focused one.
struct BrowserStartPage: View {
    enum ScrollTarget: Hashable {
        case palette
    }

    /// The window the page's palette answers for.
    let browser: BrowserStore
    let space: SpaceModel?
    let isPrivateBrowsing: Bool
    let selectedTabID: UUID?
    let isSourceAvailable: (BrowserTabRuntimeAssignment) -> Bool
    let selectTab:
        (
            BrowserTabRuntimeAssignment,
            BrowserTabRuntimeAssignment
        ) -> Bool
    let openURL: (BrowserTabRuntimeAssignment, URL) -> Bool
    let isCommandPaletteObscured: Bool
    let layout: BrowserStartPageLayout
    /// Bumped by a shell whose address field asks the palette to take focus
    /// again. Absent where the shell has no such field.
    var focusRequest: Int? = nil
    /// A shell-owned draft survives replacing the page's adaptive presentation.
    var query: Binding<String>? = nil
    var queryFocus: Binding<Bool>? = nil
    var promotion: BrowserStartPagePromotion? = nil
    /// The appearance the header reads its text tone from, for a shell that
    /// draws the header over Space branding. `nil` inherits the environment.
    var headerColorScheme: ColorScheme? = nil
    var emptySelectionActions: BrowserEmptySelectionPaletteActions? = nil
    /// The window's commands, the same the shell's overlay palette offers.
    /// The page's palette offers one only once what is typed matches it.
    var commands: BrowserCommandPaletteCommandRegistry? = nil
    /// Supplies the window's commands on demand when the embedded palette first
    /// ranks commands, avoiding eager registry construction at launch.
    var makeCommands: (@MainActor () -> BrowserCommandPaletteCommandRegistry?)? = nil
    /// Set by a shell whose page is too small for its own palette to read:
    /// the page's field then takes no typing, and a click on it opens the
    /// shell's palette over the window instead.
    var opensPaletteOverWindow: (() -> Void)? = nil

    var body: some View {
        ZStack {
            BrowserStartPageBackground(page: self)
            content
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("start-page-surface")
    }

    @ViewBuilder
    private var content: some View {
        if layout.scrollsContent || queryFocus?.wrappedValue == true {
            ScrollViewReader { proxy in
                ScrollView {
                    BrowserStartPageStack(page: self)
                        .frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: queryFocus?.wrappedValue, initial: true) { _, _ in
                    revealFocusedQuery(using: proxy)
                }
                .onGeometryChange(for: CGSize.self) { geometry in
                    geometry.size
                } action: { _ in
                    revealFocusedQuery(using: proxy)
                }
            }
        } else {
            BrowserStartPageStack(page: self)
        }
    }

    private func revealFocusedQuery(using proxy: ScrollViewProxy) {
        guard queryFocus?.wrappedValue == true else { return }
        proxy.scrollTo(ScrollTarget.palette, anchor: .top)
    }
}
