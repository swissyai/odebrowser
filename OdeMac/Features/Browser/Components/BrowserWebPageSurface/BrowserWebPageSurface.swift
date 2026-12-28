import SwiftUI

struct BrowserWebPageSurface: View {
    let page: BrowserPage
    let browser: BrowserStore
    let pagePresentation: PagePresentation
    /// Whether the window's page commands act on this page: a Peek open over
    /// the active tab, or else the tab's own page. That page alone takes the
    /// keyboard, for its find bar and as focus returns to it, so the tab
    /// under an open Peek never takes it from the Peek.
    let isPageActive: Bool
    let focusRestorationGate: BrowserWebFocusRestorationGate
    /// Where the tab holding a page sits in its Space and what it is called,
    /// for lists that follow the sidebar.
    var tabPlacement: (UUID) -> BrowserShareSourceOffer.TabPlacement? = { _ in nil }
    /// Whether the page may offer the page of an id to share: one whose tab
    /// the page's own Space shows.
    var offersPage: (UUID) -> Bool = { _ in true }
    /// Shows the tab at the other end of the page's tab sharing, when Ode
    /// knows it; the sharing bars lead there.
    var goToSharingCounterpart: (() -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The agent using the page's tab now, when one does.
    private var agent: AgentSessionState? {
        guard let tabID = browser.core.state.pages[page.corePage.id]?.tabID else { return nil }
        return browser.core.state.agentSessions.first { $0.tabIDs.contains(tabID) }
    }

    var body: some View {
        ZStack(alignment: .top) {
            BrowserPlatformWebView(
                page: page,
                isPageActive: isPageActive,
                focusRestorationGate: focusRestorationGate
            )
            .onGeometryChange(for: CGRect.self) { geometry in
                geometry.frame(in: .global)
            } action: { _ in
                (page.nativeView as? any BrowserNativePageSurfaceLifecycle)?.presentationGeometryDidChange()
            }
            .accessibilityLabel(page.live.title.isEmpty ? "Web page" : page.live.title)
            // A covered page shows its cover from the start, in place of the
            // card's own background.
            .opacity(
                BrowserPageSurfacePresentation.revealsWebContent(
                    committedNavigationCount: page.committedNavigationCount
                ) || page.shownPaintCover != nil ? 1 : 0
            )

            BrowserPageLoadingPresentation(page: page)

            if let hover = page.linkHover { BrowserLinkHoverPreview(hover: hover) }

            if page.isFindPresented {
                BrowserFindBar(
                    port: findPort,
                    capabilities: capabilities,
                    isPageActive: isPageActive
                )
                .padding(BrowserWebPageSurfaceMetrics.overlayPadding)
                .frame(
                    maxWidth: .infinity,
                    maxHeight: .infinity,
                    alignment: .topTrailing
                )
            }

            if !page.visibleEngineInfoBars.isEmpty {
                BrowserEngineInfoBarStack(page: page, goToSharingCounterpart: goToSharingCounterpart)
            }

            if let agent, let pointer = page.agentPointer {
                BrowserAgentPointerOverlay(pointer: pointer, session: agent, zoom: page.renderedPageZoom)
                    .zIndex(BrowserWebPageSurfaceMetrics.agentPointerZIndex)
            }

            // The bars along the page's foot stack, the picker's above an
            // agent's.
            VStack(spacing: BrowserWebPageSurfaceMetrics.overlayPadding) {
                if page.elementPicker.isActive {
                    BrowserElementPickerBar(picker: page.elementPicker)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if let agent {
                    // The bar needs its tab to show the agent's pending site request for it.
                    BrowserAgentPageBar(session: agent, tabID: browser.core.state.pages[page.corePage.id]?.tabID) {
                        if let tabID = browser.core.state.pages[page.corePage.id]?.tabID {
                            _ = try? browser.core.send(StopAgentTab(tabID: tabID))
                        }
                    }
                    .transition(.opacity)
                }
            }
            .padding(BrowserWebPageSurfaceMetrics.overlayPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)

            BrowserWebPageFailureOverlay(
                page: page,
                branding: browser.spaceModel(
                    matching: BrowserSpaceRuntimeAssignment(spaceID: page.spaceID, profileID: page.profileID)
                ).map(\.settings.look),
                pagePresentation: pagePresentation
            )

            interactiveOverlays
        }
        .animation(reduceMotion ? nil : OdeMotion.step, value: page.elementPicker.isActive)
        // The page's own prompts, bars and load line take its Space's accent,
        // or the private window's.
        .spaceColorRolesAvailable(for: browser.spaceModel(page.spaceID)?.settings.look)
    }

    @ViewBuilder
    private var interactiveOverlays: some View {
        let credentialPresentation = BrowserCredentialChromePresentation.resolve(
            saveCandidate: page.credentialSaveCandidate,
            fillRequest: page.credentialFillRequest
        )
        BrowserCredentialChrome(
            presentation: credentialPresentation,
            fillPort: credentialFillPort,
            savePort: credentialSavePort,
            browser: browser,
            capabilities: capabilities
        )

        if credentialPresentation == .none, page.autofillFillRequest != nil {
            BrowserAutofillChrome(
                request: page.autofillFillRequest,
                port: autofillFillPort,
                browser: browser,
                capabilities: capabilities
            )
        }

        if page.isRegionCapturePresented {
            BrowserRegionCaptureOverlay(page: page)
                .zIndex(BrowserWebPageSurfaceMetrics.regionCaptureZIndex)
        }

        if let offer = page.shareSourceOffer {
            BrowserShareSourcePicker(
                offer: offer.keeping(offersPage), requestingPageID: page.corePage.id, tabPlacement: tabPlacement,
                requestingTabName: tabPlacement(page.corePage.id)?.name ?? page.live.title
            ) { choice in
                page.answer(offer, with: choice)
            }
            .id(offer.id)
            .zIndex(BrowserWebPageSurfaceMetrics.sharePickerZIndex)
        }

        if let feedback = page.developerCaptureFeedback {
            BrowserDeveloperCaptureFeedbackView(feedback: feedback)
                .zIndex(BrowserWebPageSurfaceMetrics.feedbackZIndex)
        }
    }

    /// The questions the find bar asks, bound to this surface's page.
    private var findPort: BrowserFindPort {
        BrowserFindPort(
            find: { query, direction in
                page.find(query, direction: direction)
            },
            query: { page.findQuery },
            matchState: { page.findMatchState },
            matches: { page.findMatches },
            focusRequest: { page.findFocusRequest },
            focusesQueryField: { page.findFocusesQueryField },
            dismiss: page.dismissFind,
            supportsReplace: true,
            isReplacePresented: { page.isFindReplacePresented },
            toggleReplace: page.toggleFindReplace,
            replacement: { page.findReplacement },
            setReplacement: page.setFindReplacement,
            focusTarget: { page.findFocusTarget },
            replaceFeedback: { page.findReplaceFeedback },
            replaceNext: page.replaceNextInPage,
            replaceAll: page.replaceAllInPage
        )
    }

    /// What a credential fill prompt asks of this surface's page.
    ///
    /// The zoom is carried because this shell anchors the prompt under the
    /// field that raised it, and the page reports that field in its own CSS
    /// pixels. The chrome is a sibling of the web view inside one box, so the
    /// zoom is the only thing between the two.
    private var credentialFillPort: BrowserCredentialFillPort {
        BrowserCredentialFillPort(
            spaceID: page.spaceID,
            contentScale: page.renderedPageZoom,
            siteIconData: page.faviconData,
            fill: { credential, requestID in
                try await page.fillCredential(credential, for: requestID)
            },
            fillGeneratedPassword: { password, requestID in
                try await page.fillGeneratedPassword(password, for: requestID)
            },
            dismiss: page.dismissCredentialFillRequest
        )
    }

    /// What the save prompt asks of this surface's page. This shell makes no
    /// offer to the system's Passwords app, so it binds none.
    private var credentialSavePort: BrowserCredentialSavePort {
        BrowserCredentialSavePort(
            spaceID: page.spaceID,
            presentedCandidateID: { page.credentialSaveCandidate?.id },
            dismiss: page.dismissCredentialSaveCandidate,
            offerToSystemPasswords: nil
        )
    }

    private var autofillFillPort: BrowserAutofillFillPort {
        BrowserAutofillFillPort(
            spaceID: page.spaceID,
            profileID: page.profileID,
            contentScale: page.renderedPageZoom,
            currentRequest: { page.autofillFillRequest },
            fillAddress: { address, requestID in
                try await page.fillAddress(address, for: requestID)
            },
            fillPaymentCard: { card, requestID in
                try await page.fillPaymentCard(card, for: requestID)
            },
            dismiss: page.dismissAutofillFillRequest
        )
    }

    /// What this shell can do: a pointer rests over the chrome and nothing is
    /// aimed at with a finger.
    private var capabilities: BrowserInteractionCapabilities {
        BrowserInteractionCapabilities()
    }
}

private struct BrowserPageLoadingPresentation: View {
    /// How long a page's first load runs before the surface says it is
    /// opening. A load that finishes sooner goes straight from the page
    /// before to the page, as a browser's does, with nothing in between.
    private static let initialLoadingStatusDelay: Duration = .milliseconds(400)
    /// The line's height along the top of the page.
    private static let lineHeight: CGFloat = 2

    let page: BrowserPage

    @Environment(\.spaceColorRoles) private var spaceColorRoles
    @Environment(\.colorScheme) private var colorScheme
    /// Whether the first load has run long enough to say the page is opening.
    @State private var initialStatusIsDue = false

    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay {
                if showsInitialStatus, initialStatusIsDue {
                    initialStatus
                }
            }
            .task(id: showsInitialStatus) {
                initialStatusIsDue = false
                guard showsInitialStatus else { return }
                try? await Task.sleep(for: Self.initialLoadingStatusDelay)
                guard !Task.isCancelled else { return }
                initialStatusIsDue = true
            }
            .overlay(alignment: .top) {
                BrowserPageLoadLine(indicator: page.loadIndicator, color: lineColor, height: Self.lineHeight)
            }
            .allowsHitTesting(false)
    }

    /// The Space's solid accent, the color its window's own controls fill
    /// with, else Ode's.
    private var lineColor: Color {
        spaceColorRoles?.applying(in: colorScheme)?.accentSolid.color ?? OdeBrandTheme.accent
    }

    private var initialStatus: some View {
        VStack(spacing: BrowserWebPageSurfaceMetrics.initialLoadingSpacing) {
            ProgressView()
                .controlSize(.small)
                .accessibilityHidden(true)
            openingLabel
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("browser-initial-loading-status")
    }

    private var openingLabel: Text {
        guard let host = page.live.displayURL?.host(), !host.isEmpty else {
            return Text(
                "Opening page…",
                comment: "Initial status while a web page begins navigating."
            )
        }
        return Text(
            "Opening \(host)…",
            comment: "Initial page loading status; the value is the destination host."
        )
    }

    private var hasFailure: Bool {
        page.live.failure != nil || page.webContentFailureMessage != nil
    }

    /// A first load the engine is running, which no failure has ended.
    private var showsInitialStatus: Bool {
        page.isEngineLoading && page.committedNavigationCount == 0 && !hasFailure
    }
}

/// The 2 pt line along the top of a loading page, drawn from its indicator
/// at each display frame while it has something to draw: the line in the
/// Space's color, with a soft highlight travelling along it. An idle
/// indicator leaves no timeline behind, so a loaded page draws no frames for it.
private struct BrowserPageLoadLine: View {
    let indicator: BrowserLoadIndicator
    let color: Color
    let height: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if indicator.isActive {
            line
        }
    }

    private var line: some View {
        TimelineView(.animation) { context in
            let frame = indicator.frame(at: context.date.timeIntervalSinceReferenceDate, reduceMotion: reduceMotion)
            GeometryReader { geometry in
                let width = geometry.size.width * frame.fraction
                ZStack(alignment: .leading) {
                    Rectangle().fill(color).frame(width: width)
                    if let highlight = frame.highlight, width > 0 {
                        LinearGradient(
                            colors: [.white.opacity(0), .white.opacity(0.55), .white.opacity(0)],
                            startPoint: .leading, endPoint: .trailing
                        )
                        .frame(width: min(width, 96))
                        .offset(x: (width - min(width, 96)) * highlight)
                        .blendMode(.plusLighter)
                    }
                }
                .frame(width: width, height: height, alignment: .leading)
                .clipped()
                .opacity(frame.opacity)
            }
            .frame(height: height)
        }
        .accessibilityHidden(true)
        .accessibilityIdentifier("browser-page-load-line")
    }
}
