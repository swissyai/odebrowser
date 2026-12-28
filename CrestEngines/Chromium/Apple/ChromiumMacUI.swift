#if ODE_CHROMIUM_HOST
    import AppKit

    /// Ode's own UI, as Chromium's Mac shell asks for it: its windows, the
    /// application's quit, reopen and external opens, system sign-in, and what
    /// the engine's browser window asks of Ode's. Ode's shared Mac shell
    /// answers each one; the composition answers what only Chromium asks.
    @MainActor
    final class ChromiumMacUI: NSObject, OdeMacUI {
        // MARK: - Types

        private final class Placement: NSObject, OdeEngineWindowPlacement {
            let window: UUID
            let space: UUID

            init(window: UUID, space: UUID) {
                self.window = window
                self.space = space
            }
        }

        private final class PopupAnchor: NSObject, OdeExtensionPopupAnchor {
            let view: NSView
            let rect: NSRect

            init(view: NSView, rect: NSRect) {
                self.view = view
                self.rect = rect
            }
        }

        // MARK: - Variables

        private var shell: BrowserMacShell? { ChromiumComposition.shell }

        // MARK: - Actions - Windows

        func window(id: UUID?) -> NSWindow? {
            shell?.window(for: id)
        }

        func restoredFrame(for window: NSWindow) -> NSRect {
            (window as? BrowserMacWindow)?.restoredFrame ?? window.frame
        }

        func wasZoomedBeforeFullScreen(_ window: NSWindow) -> Bool {
            (window as? BrowserMacWindow)?.wasZoomedBeforeFullScreen ?? false
        }

        func reserveEngineWindow(profile: UUID, ownWindow: Bool) -> (any OdeEngineWindowPlacement)? {
            shell?.reserveEngineWindow(forProfile: profile, ownWindow: ownWindow).map {
                Placement(window: $0.window, space: $0.space)
            }
        }

        func presentEngineWindow(_ windowID: UUID, space spaceID: UUID, focused: Bool) {
            shell?.presentEngineWindow(windowID, space: spaceID, focused: focused)
        }

        // MARK: - Actions - Application

        func deferQuit() -> Bool { ChromiumComposition.deferQuit() }

        func reopen() -> Bool { shell?.reopen() ?? false }

        func openExternal(_ urls: [URL]) -> Bool { shell?.openExternal(urls) ?? false }

        func dockMenu() -> NSMenu? { shell?.dockMenu() }

        func openAuthenticationSession(_ url: URL, window windowID: UUID) -> Bool {
            guard let host = ChromiumComposition.engineHost else { return false }
            return shell?.openAuthenticationSession(url, window: windowID) {
                host.cancelAuthenticationSession(window: windowID)
            } ?? false
        }

        func closeAuthenticationSession(window windowID: UUID) {
            shell?.closeAuthenticationSession(windowID)
        }

        // MARK: - Actions - The engine's browser window

        /// A key the engine is about to hand a page, which sees it first unless
        /// its command's preference says otherwise. The engine hands a key the
        /// page lets go to the menu bar.
        func handleShortcut(_ event: NSEvent) -> Bool { shell?.handleShortcut(event, at: .beforePage) ?? false }

        func focusLocation() { shell?.focusLocation() }

        func bookmarkActivePage() { shell?.bookmarkActivePage() }

        func translatePage() { ChromiumComposition.translatePage() }

        func translate(_ text: String) { ChromiumComposition.translateText(text) }

        func showTabSearch() { shell?.showTabSearch() }

        func showUnavailable(_ feature: UnavailableEngineFeature) {
            let notice = ChromiumUnavailableFeatureNotice.notice(for: feature)
            ChromiumComposition.showNativeNotice(String(localized: notice.message), icon: notice.symbol)
        }

        func showEngineNotice(_ message: String, kind: EngineNoticeKind) {
            ChromiumComposition.showNativeNotice(message, icon: kind == .linkCopied ? "link" : "checkmark.circle")
        }

        // MARK: - Actions - Pages

        func addPageMenuItems(to menu: NSMenu, page pageID: UUID, link: URL?, selection: String?) {
            ChromiumComposition.chromiumEngine?.page(pageID)?.addMenuItems(to: menu, link: link, selection: selection)
        }

        func beginLinkDrag(_ url: URL, title: String, page pageID: UUID) -> Bool {
            ChromiumComposition.chromiumEngine?.page(pageID)?.beginLinkDrag(url, title: title) == true
        }

        func admitsAgentNavigation(to url: URL?, inWindow: Bool, page pageID: UUID, from currentURL: URL?) -> Bool {
            let tabID = ChromiumComposition.core?.state.pages[pageID]?.tabID
            guard
                let source = BrowserAgentOriginGate.sessions.source(
                    forPage: pageID, inTab: tabID, current: currentURL)
            else { return true }
            if inWindow {
                return BrowserAgentOriginGate.sessions.admitsWindow(
                    at: url, inTab: source.tabID, from: source.current)
            }
            guard let url else {
                guard let fallback = URL(string: "about:invalid") else { return false }
                return BrowserAgentOriginGate.sessions.admits(
                    navigationTo: fallback, inTab: source.tabID, from: source.current)
            }
            return BrowserAgentOriginGate.sessions.admits(
                navigationTo: url, inTab: source.tabID, from: source.current)
        }

        func inheritAgentSource(page pageID: UUID, fromPage sourcePageID: UUID, currentURL: URL?) {
            let tabID = ChromiumComposition.core?.state.pages[sourcePageID]?.tabID
            guard
                let source = BrowserAgentOriginGate.sessions.source(
                    forPage: sourcePageID, inTab: tabID, current: currentURL)
            else { return }
            BrowserAgentOriginGate.sessions.inherit(pageID: pageID, fromTab: source.tabID, current: source.current)
        }

        // MARK: - Actions - Extensions

        /// The extension's pinned tile in the page's window, as a click on it
        /// would use, or else the pointer, as a click in Site Controls would.
        func extensionPopupAnchor(_ extensionID: String, page pageID: UUID) -> (any OdeExtensionPopupAnchor)? {
            guard let window = ChromiumComposition.chromiumEngine?.page(pageID)?.surface.window else { return nil }
            let anchor =
                BrowserExtensionToolbarAnchorRegistry.anchor(for: extensionID, in: window)
                ?? BrowserExtensionPopupAnchor(screenPoint: NSEvent.mouseLocation, sourceWindow: window)
            return anchor.presentationSource(fallbackWindow: window).map { PopupAnchor(view: $0.view, rect: $0.rect) }
        }
    }

    /// What Ode says, and the symbol it shows, for a Chromium feature whose
    /// own UI this build never shows.
    private struct ChromiumUnavailableFeatureNotice: Sendable {
        // MARK: - Static Variables

        static let autofill = ChromiumUnavailableFeatureNotice(
            feature: .autofill, message: "Autofill is not connected in Ode yet.", symbol: "person")
        static let addressAutofill = ChromiumUnavailableFeatureNotice(
            feature: .addressAutofill, message: "Address autofill is not available in Ode yet.",
            symbol: "person.text.rectangle")
        static let addressAutofillSignIn = ChromiumUnavailableFeatureNotice(
            feature: .addressAutofillSignIn, message: "Address autofill sign-in is not available in Ode yet.",
            symbol: "person.crop.circle.badge.plus")
        static let autofillAI = ChromiumUnavailableFeatureNotice(
            feature: .autofillAI, message: "Autofill with AI is not available in Ode yet.", symbol: "sparkles")
        static let autofillOffers = ChromiumUnavailableFeatureNotice(
            feature: .autofillOffers, message: "Autofill offers are not available in Ode yet.", symbol: "tag")
        static let autofillReauthentication = ChromiumUnavailableFeatureNotice(
            feature: .autofillReauthentication, message: "Autofill reauthentication is not available in Ode yet.",
            symbol: "lock.shield")
        static let paymentAutofill = ChromiumUnavailableFeatureNotice(
            feature: .paymentAutofill, message: "Payment autofill is not available in Ode yet.",
            symbol: "creditcard")
        static let virtualCardEnrollment = ChromiumUnavailableFeatureNotice(
            feature: .virtualCardEnrollment, message: "Virtual card enrollment is not available in Ode yet.",
            symbol: "creditcard.trianglebadge.exclamationmark")
        static let profiles = ChromiumUnavailableFeatureNotice(
            feature: .profiles, message: "Profiles are not available in Ode yet.", symbol: "person.crop.circle")
        static let eyeDropper = ChromiumUnavailableFeatureNotice(
            feature: .eyeDropper, message: "The eye dropper is not available in Ode yet.", symbol: "eyedropper")
        static let caretBrowsing = ChromiumUnavailableFeatureNotice(
            feature: .caretBrowsing, message: "Caret browsing is not available in Ode yet.", symbol: "text.cursor")
        static let privateBrowsing = ChromiumUnavailableFeatureNotice(
            feature: .privateBrowsing, message: "This private browsing option is not available in Ode yet.",
            symbol: "eye.slash")
        static let chromeLabs = ChromiumUnavailableFeatureNotice(
            feature: .chromeLabs, message: "Chrome Labs is not available in Ode.", symbol: "flask")

        /// Every feature the host header names, each with its notice.
        static let all: [ChromiumUnavailableFeatureNotice] = [
            autofill, addressAutofill, addressAutofillSignIn, autofillAI, autofillOffers, autofillReauthentication,
            paymentAutofill, virtualCardEnrollment, profiles, eyeDropper, caretBrowsing, privateBrowsing, chromeLabs,
        ]

        /// The notice for a feature a newer host names before Ode has words
        /// for it.
        static let fallback = ChromiumUnavailableFeatureNotice(
            feature: nil, message: "This is not available in Ode yet.", symbol: "info.circle")

        // MARK: - Variables

        let feature: UnavailableEngineFeature?
        let message: LocalizedStringResource
        let symbol: String

        // MARK: - Actions - Lookup

        static func notice(for feature: UnavailableEngineFeature) -> ChromiumUnavailableFeatureNotice {
            all.first { $0.feature == feature } ?? fallback
        }
    }
#endif
