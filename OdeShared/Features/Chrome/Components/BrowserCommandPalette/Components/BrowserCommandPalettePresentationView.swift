import SwiftUI

struct BrowserCommandPalettePresentationView: View {
    let model: BrowserCommandPaletteModel
    let presentation: BrowserCommandPalettePresentation
    let morphNamespace: Namespace.ID?
    let overlayContentLeadingInset: CGFloat
    var overlayContentInsets: EdgeInsets? = nil
    /// The frame of the address field a palette grows out of, in the space
    /// the palette is laid out in.
    var fieldFrame: CGRect? = nil
    let queryIsFocused: BrowserCommandPaletteFocusBinding

    @Environment(\.browserCommandPaletteMinimumCardTop) private var minimumCardTop

    @ViewBuilder
    var body: some View {
        if presentation.centersOverWindow {
            GeometryReader { proxy in
                let availableHeight =
                    proxy.size.height - contentInsets.top - contentInsets.bottom
                let restingTop = BrowserCommandPaletteLayout.overlayTopInset(availableHeight: availableHeight)
                // Only a short window moves the card down, and its results
                // give up the same room, so its bottom edge stays in place.
                let clearance = max(0, minimumCardTop - contentInsets.top - restingTop)
                let maximumResultAreaHeight =
                    BrowserCommandPaletteLayout
                    .overlayResultAreaHeight(availableHeight: availableHeight - clearance)

                ZStack {
                    BrowserCommandPaletteScrim(dismiss: model.dismiss)
                    BrowserCommandPaletteCard(
                        model: model,
                        presentation: presentation,
                        maximumResultAreaHeight: maximumResultAreaHeight,
                        morphNamespace: morphNamespace,
                        restingWidth: BrowserCommandPaletteLayout.overlayCardWidth(
                            availableWidth: proxy.size.width - sideInset * 2
                        ),
                        queryIsFocused: queryIsFocused
                    )
                    .padding(.horizontal, BrowserCommandPaletteMetrics.overlayCardPadding)
                    .padding(.top, restingTop + clearance)
                    .padding(.bottom, BrowserCommandPaletteMetrics.overlayCardPadding)
                    // The top edge stays put while results change; the card grows down.
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    // Centered in the window, not over the page beside the
                    // sidebar: the scrim covers both, so only the chrome above
                    // and below the page moves the card.
                    .padding(.top, contentInsets.top)
                    .padding(.bottom, contentInsets.bottom)
                    .padding(.horizontal, sideInset)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else if presentation.growsFromField, let fieldFrame {
            GeometryReader { proxy in
                let region = BrowserCommandPaletteLayout.fieldRegion(
                    field: fieldFrame, in: proxy.size, safeAreaTop: proxy.safeAreaInsets.top,
                    presentation: presentation)

                ZStack(alignment: .topLeading) {
                    // A click or tap anywhere but the palette closes it.
                    BrowserPlatformCommandPaletteDismissLayer(dismiss: model.dismiss)
                        .accessibilityHidden(true)
                    BrowserCommandPaletteCard(
                        model: model,
                        presentation: presentation,
                        maximumResultAreaHeight: BrowserCommandPaletteLayout.fieldResultAreaHeight(
                            regionHeight: region.height, presentation: presentation),
                        morphNamespace: morphNamespace,
                        restingWidth: region.width,
                        queryIsFocused: queryIsFocused
                    )
                    // The input line rests on the field; the results grow away
                    // from it.
                    .frame(
                        width: region.width, height: region.height,
                        alignment: presentation.listsUpward ? .bottom : .top
                    )
                    .offset(x: region.minX, y: region.minY)
                }
            }
        } else {
            BrowserCommandPaletteCard(
                model: model,
                presentation: presentation,
                maximumResultAreaHeight: BrowserCommandPaletteLayout.maximumResultAreaHeight,
                morphNamespace: nil,
                restingWidth: nil,
                queryIsFocused: queryIsFocused
            )
        }
    }

    /// The part of the overlay the page's chrome keeps, which the card and
    /// its results stay clear of vertically.
    private var contentInsets: EdgeInsets {
        overlayContentInsets
            ?? EdgeInsets(top: 0, leading: overlayContentLeadingInset, bottom: 0, trailing: 0)
    }

    /// What both sides keep, such as a safe area or the window's frame; a
    /// sidebar on one side does not move the card off the window's center.
    private var sideInset: CGFloat {
        min(contentInsets.leading, contentInsets.trailing)
    }
}

extension EnvironmentValues {
    /// How far below the top of its layer an overlay card's top edge rests
    /// at least, such as below a window's own buttons.
    @Entry var browserCommandPaletteMinimumCardTop: CGFloat = 0
}
