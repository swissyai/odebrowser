import SwiftUI

/// The tour on the guide's page: the step's cue with its headline at one
/// height on every step, the person who fits the moment under it, and the
/// count and Skip tour at the bottom until the tour is done.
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
                    tour: tour, runCommand: runCommand, size: layout.size, reservesRows: true,
                    showGuide: showGuide
                )
                .padding(.top, layout.headlineTop)
                if let figureHeight = layout.figureHeight {
                    Image(decorative: figure)
                        .resizable().scaledToFit()
                        .frame(height: figureHeight)
                        .padding(.top, layout.figureSpacing)
                        .accessibilityHidden(true)
                }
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

    /// The finished tour has no count, and its ways on sit under its text.
    @ViewBuilder private var footer: some View {
        if let position = tour.step.position {
            HStack(spacing: OdeSpacing.large) {
                BrowserGettingStartedTourCount(position: position)
                BrowserGettingStartedTourSkip(tour: tour)
            }
        }
    }
}

/// Where the tour's parts sit on a page `height` tall. The cue keeps the row
/// for its keys at full height on every step, so centring a block of fixed
/// height above the footer puts the headline at one height for the whole tour.
private struct BrowserGettingStartedTourLayout {
    // MARK: - Static Variables

    static let footerHeight: CGFloat = 40
    /// A figure drawn smaller than this is an illegible spot, so it is left out.
    static let smallestFigure: CGFloat = 64

    // MARK: - Variables

    let size: BrowserGettingStartedTourCue.Size
    /// The figure's height, or nil where it would be too small to read.
    let figureHeight: CGFloat?
    let figureSpacing: CGFloat
    let verticalPadding: CGFloat
    let headlineTop: CGFloat

    // MARK: - Initializers

    init(height: CGFloat) {
        size = height < 285 ? .small : height < 430 ? .medium : .large
        let figure: CGFloat = size == .large ? 130 : size == .medium ? 65 : 32
        let spacing = size == .large ? OdeSpacing.extraExtraLarge : OdeSpacing.medium
        let drawsFigure = figure >= Self.smallestFigure
        figureHeight = drawsFigure ? figure : nil
        figureSpacing = spacing
        verticalPadding = size == .large ? OdeSpacing.medium : OdeSpacing.extraSmall
        let cue =
            size.headlineSize * 1.2 + size.reasonSpacing + size.textSize * 1.3 + size.actionSpacing
            + size.keysHeight
        let block = cue + (drawsFigure ? spacing + figure : 0)
        headlineTop = max(0, (height - verticalPadding * 2 - Self.footerHeight - block) / 2)
    }
}
