import SwiftUI

extension EnvironmentValues {
    @Entry var browserPagePresentationWindowID: UUID? = nil
    /// How the window shows the Space this page is drawn in.
    @Entry var browserPagePresentation = BrowserPagePresentation.presented
    @Entry var browserWebFocusRestorationGate =
        BrowserWebFocusRestorationGate.suppressed
    /// The browser window whose chrome can hold keyboard focus over the pages
    /// under a view. The environment carries the window rather than its focus,
    /// so focus moving re-renders only the views that hand focus to a page,
    /// not every view in the window.
    @Entry var browserWebFocusWindow: BrowserRootModel? = nil
}

struct BrowserPlatformWebView: NSViewRepresentable {
    @Environment(\.browserPagePresentationWindowID) private var presentationWindowID
    @Environment(\.browserPagePresentation) private var presentation
    @Environment(\.browserWebContentCornerRadius) private var cornerRadius
    @Environment(\.browserWebContentRoundsTopCorners) private var roundsTopCorners
    let page: BrowserPage
    let isPageActive: Bool
    let focusRestorationGate: BrowserWebFocusRestorationGate

    func makeNSView(context: Context) -> BrowserWebHostView {
        let host = BrowserWebHostView()
        let throttlingAllowed = allowsOcclusionThrottling
        host.updatePresentation(
            presentation,
            allowsOcclusionThrottling: throttlingAllowed,
            backdropColor: throttlingAllowed ? page.expectedBackground(for: page.live.documentURL) : nil
        )
        host.attach(
            page.nativeView,
            focusRestoration: page.focusRestoration,
            allowsAttachment: allowsAttachment
        )
        host.updateFocusPresentation(
            isPageActive: isPageActive,
            gate: focusRestorationGate
        )
        host.updateCornerRadius(cornerRadius, roundsTopCorners: roundsTopCorners)
        host.updateCover(page.shownPaintCover)
        return host
    }

    func updateNSView(_ host: BrowserWebHostView, context: Context) {
        host.attach(
            page.nativeView,
            focusRestoration: page.focusRestoration,
            allowsAttachment: allowsAttachment
        )
        host.updateFocusPresentation(
            isPageActive: isPageActive,
            gate: focusRestorationGate
        )
        // After the attachment, so a page that arrives with its Space comes
        // on screen once, and with the focus the update just settled.
        let throttlingAllowed = allowsOcclusionThrottling
        host.updatePresentation(
            presentation,
            allowsOcclusionThrottling: throttlingAllowed,
            backdropColor: throttlingAllowed ? page.expectedBackground(for: page.live.documentURL) : nil
        )
        host.updateCornerRadius(cornerRadius, roundsTopCorners: roundsTopCorners)
        host.updateCover(page.shownPaintCover)
    }

    static func dismantleNSView(_ host: BrowserWebHostView, coordinator: Void) {
        host.detach()
    }

    private var allowsAttachment: Bool {
        guard let presentationWindowID, let owner = page.windowRouting?.pool else { return true }
        return owner.windowID == presentationWindowID
    }

    private var allowsOcclusionThrottling: Bool {
        if let pool = page.windowRouting?.pool {
            return pool.allowsOcclusionThrottling(for: page)
        }
        guard page.committedNavigationCount > 0, !page.isContentFullscreen else { return false }
        let media = page.corePage.state?.live.media ?? []
        return media.isEmpty && page.pictureInPicture?.protectsPageResidency != true
    }
}
