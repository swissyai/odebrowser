import SwiftUI

/// Layout is an appearance preference. Browsing and setup remain in the core;
/// these bindings write the existing Appearance settings only on confirmation.
struct BrowserOnboardingLayoutContent: View {
    // MARK: - Variables

    let storedLayout: String
    let storedRight: Bool
    @Binding var selection: BrowserOnboardingTabPlacement?
    var addressPlacement = BrowserAddressPlacement.defaultValue
    /// Whether the person already browses with a layout the page can keep,
    /// as when setup runs again from the app; a first run has none yet.
    var offersCurrentLayout = true

    let back: BrowserOnboardingBackAction
    /// Opens Ode with the layout as it is, offered when setup runs again.
    let keepCurrentLayout: () -> Void
    let confirmLayout: (BrowserOnboardingTabPlacement) -> Void

    private var chosen: BrowserOnboardingTabPlacement {
        selection ?? BrowserOnboardingTabPlacement.current(layout: storedLayout, onRight: storedRight)
    }

    // MARK: - Actions - Presentation

    var body: some View {
        // The footer stays in view below the scrolling choices, as on the
        // other setup pages, however short the window.
        VStack(spacing: 0) {
            // A short window takes a shorter preview before anything scrolls.
            ViewThatFits(in: .vertical) {
                choices(previewHeight: 320)
                choices(previewHeight: 240)
                ScrollView { choices(previewHeight: 240) }
                    .scrollBounceBehavior(.basedOnSize)
            }
            .frame(maxHeight: .infinity, alignment: .top)
            BrowserOnboardingFooter(back: back) {
                HStack(spacing: 18) {
                    if offersCurrentLayout {
                        Button("Keep current layout", action: keepCurrentLayout)
                            .buttonStyle(.odeSecondary)
                    }
                    BrowserOnboardingContinueButton("Open Ode") {
                        confirmLayout(chosen)
                    }
                }
            }
            .frame(maxWidth: 860)
            .padding(.horizontal, BrowserOnboardingStageMetrics.inset)
            .padding(.bottom, OdeSpacing.small)
            .frame(maxWidth: .infinity)
        }
    }

    private func choices(previewHeight: CGFloat) -> some View {
        VStack(spacing: 20) {
            BrowserOnboardingHeadline("Where do you want your tabs?")
                .multilineTextAlignment(.center)
            // The headline asks the question; the label stays for VoiceOver.
            Picker("Tab placement", selection: Binding(get: { chosen }, set: { selection = $0 })) {
                ForEach(BrowserOnboardingTabPlacement.all, id: \.self) { placement in
                    Text(placement.title).tag(placement)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .odeControlPointer()
            .frame(maxWidth: 580)
            BrowserOnboardingWindowPreview(
                branding: SpaceColorPreset.azure.branding, symbol: "house.fill",
                name: String(localized: "Personal"),
                tabLayout: chosen.layout, sidebarOnRight: chosen.onRight, addressPlacement: addressPlacement
            ) {
                VStack(spacing: 18) {
                    Image(systemName: "mountain.2").font(.system(size: 60, weight: .ultraLight))
                    Text("Weekend plans").font(OdeTypography.display(34))
                }
                .foregroundStyle(OdeBrandTheme.textDisplay)
            }
            .frame(height: previewHeight)
            .padding(.horizontal, BrowserOnboardingStageMetrics.inset)
            if chosen.layout.showsTopBar {
                Text("Folders, History and Downloads stay in the sidebar.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            BrowserOnboardingBodyText("You can change this any time in Settings.")
        }
        .frame(maxWidth: 860)
        .padding(.top, BrowserOnboardingStageMetrics.headlineTop)
        .padding(.bottom, 20)
        .padding(.horizontal, BrowserOnboardingStageMetrics.inset)
        .frame(maxWidth: .infinity)
    }
}

/// The three supported combinations of the existing appearance controls.
struct BrowserOnboardingTabPlacement: Hashable {
    // MARK: - Static Variables

    static let left = Self(title: "Left sidebar", layout: .sidebar, onRight: false)
    static let right = Self(title: "Right sidebar", layout: .sidebar, onRight: true)
    static let top = Self(title: "Tabs across the top", layout: .top, onRight: false)
    static let all = [left, right, top]

    // MARK: - Variables

    let title: LocalizedStringResource
    let layout: BrowserTabLayout
    let onRight: Bool

    // MARK: - Actions - Selection

    static func current(layout: String, onRight: Bool) -> Self {
        BrowserTabLayout.named(layout).showsTopBar ? .top : onRight ? .right : .left
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.layout == rhs.layout && lhs.onRight == rhs.onRight
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(layout)
        hasher.combine(onRight)
    }
}

#if DEBUG
    #Preview("Tab placement") {
        @Previewable @State var layout = BrowserTabLayout.sidebar.name
        @Previewable @State var right = false
        @Previewable @State var selection: BrowserOnboardingTabPlacement?
        BrowserOnboardingLayoutContent(
            storedLayout: layout, storedRight: right, selection: $selection,
            back: BrowserOnboardingBackAction(closes: false, action: {}), keepCurrentLayout: {},
            confirmLayout: { placement in
                layout = placement.layout.name
                if !placement.layout.showsTopBar { right = placement.onRight }
            }
        )
        .frame(width: 980, height: 660)
    }
#endif
