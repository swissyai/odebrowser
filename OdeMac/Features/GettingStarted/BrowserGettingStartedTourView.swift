import SwiftUI

/// The tour on the guide's page: the step's cue with its headline at one
/// height on every step, the person who fits the moment under it, and the
/// way on at the bottom.
struct BrowserGettingStartedTourView: View {
    // MARK: - Variables

    let tour: BrowserGettingStartedTour
    let runCommand: (ShortcutCommand) -> Bool
    let showGuide: () -> Void

    // MARK: - Actions - Presentation

    var body: some View {
        GeometryReader { geometry in
            let layout = BrowserGettingStartedTourLayout(height: geometry.size.height)
            VStack(spacing: 0) {
                BrowserGettingStartedTourCue(
                    tour: tour, runCommand: runCommand, size: layout.size, reservesRows: true
                )
                .padding(.top, layout.headlineTop)
                Image(decorative: figure)
                    .resizable().scaledToFit()
                    .frame(height: layout.figureHeight)
                    .padding(.top, layout.figureSpacing)
                    .accessibilityHidden(true)
                Spacer(minLength: 0)
                footer
            }
            .padding(.vertical, layout.verticalPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .opacity(tour.isCommandBarPresented ? 0 : 1)
            .allowsHitTesting(!tour.isCommandBarPresented)
            .accessibilityHidden(tour.isCommandBarPresented)
        }
        .foregroundStyle(OdeBrandTheme.textDisplay)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Getting Started tour")
    }

    /// Thinking while the step is finding the Command Bar, arms folded once
    /// tabs are in order, smiling when the tour is done. The answer step
    /// happens in the Command Bar, which shows no one.
    private var figure: String {
        switch tour.step {
        case .commandBar, .answer: "OdeWelcomeBeret"
        case .save: "OdeWelcomeFriendBeret"
        case .finished: "OdeWelcomeFriendCap"
        }
    }

    @ViewBuilder private var footer: some View {
        if tour.step == .finished {
            HStack(spacing: OdeSpacing.medium) {
                Button("Browse", systemImage: "arrow.right") { tour.finishBrowsing() }
                    .buttonStyle(.odePrimary)
                Button("Full guide", systemImage: "book", action: showGuide)
                    .buttonStyle(.odeSecondary)
            }
        } else {
            HStack(spacing: OdeSpacing.large) {
                if let position = tour.step.position {
                    BrowserGettingStartedTourCount(position: position)
                }
                BrowserGettingStartedTourSkip(tour: tour)
            }
        }
    }
}

/// Where the tour's parts sit on a page `height` tall. The cue keeps its rows
/// at full height on every step, so centring a block of fixed height above
/// the footer puts the headline at one height for the whole tour.
private struct BrowserGettingStartedTourLayout {
    // MARK: - Static Variables

    static let footerHeight: CGFloat = 40

    // MARK: - Variables

    let size: BrowserGettingStartedTourCue.Size
    let figureHeight: CGFloat
    let figureSpacing: CGFloat
    let verticalPadding: CGFloat
    let headlineTop: CGFloat

    // MARK: - Initializers

    init(height: CGFloat) {
        size = height < 285 ? .small : height < 430 ? .medium : .large
        figureHeight = size == .large ? 130 : size == .medium ? 65 : 32
        figureSpacing = size == .large ? OdeSpacing.extraExtraLarge : OdeSpacing.medium
        verticalPadding = size == .large ? OdeSpacing.medium : OdeSpacing.extraSmall
        let cue =
            size.headlineSize * 1.2 + size.reasonSpacing + size.textSize * 1.3 + size.actionSpacing
            + size.keysHeight + OdeSpacing.medium + BrowserGettingStartedTourCue.Size.completedHeight
        let block = cue + figureSpacing + figureHeight
        headlineTop = max(0, (height - verticalPadding * 2 - Self.footerHeight - block) / 2)
    }
}
