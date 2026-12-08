import SwiftUI

/// Puts the walkthrough over this window: step 1's full surface, then the
/// soft panel for the steps the person does in the live window. It hears
/// outcomes only; the window keeps its own input and shortcuts.
struct BrowserWalkthroughPresentation: ViewModifier {
    let model: BrowserMacWindowModel

    func body(content: Content) -> some View {
        content
            .environment(model.chrome.walkthrough)
            .overlay {
                if let walkthrough = model.chrome.walkthrough, walkthrough.isRunning || walkthrough.isAnswering {
                    BrowserWalkthroughOverlay(walkthrough: walkthrough)
                }
            }
            .onChange(of: model.browser.walkthroughRequest, initial: true) { _, request in
                guard let request else { return }
                model.chrome.walkthrough?.start(after: request, automatically: true)
                model.browser.walkthroughRequest = nil
            }
            .onChange(of: model.browser.sessionRevision) {
                model.chrome.walkthrough?.sessionChanged()
            }
    }
}

/// The walkthrough's layer: the full surface on step 1 and while it answers
/// the chord, the panel afterwards. Only the panel takes clicks once the
/// window is live.
struct BrowserWalkthroughOverlay: View {
    let walkthrough: BrowserWalkthrough

    var body: some View {
        GeometryReader { proxy in
            if walkthrough.showsSurface {
                BrowserWalkthroughSurface(walkthrough: walkthrough, size: proxy.size)
            } else if let step = walkthrough.step {
                BrowserWalkthroughPanel(
                    walkthrough: walkthrough, step: step, scale: BrowserWalkthroughMetrics.scale(for: proxy.size)
                )
                .padding(BrowserWalkthroughMetrics.panelMargin)
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .bottomTrailing)
            }
        }
        .ignoresSafeArea()
    }
}

/// Sizes shared by the surface and the panel, from the window's size.
enum BrowserWalkthroughMetrics {
    /// The key side at window widths of 1,200 points and above.
    static let keySide: CGFloat = 96
    static let minimumKeySide: CGFloat = 68
    static let keyGap: CGFloat = 12
    static let panelMargin: CGFloat = 28

    /// Everything on the surface is drawn at this scale: 1 at 1,200 points
    /// wide and above, narrower below, never so narrow a key is under 68 points.
    static func scale(for size: CGSize) -> CGFloat {
        max(minimumKeySide / keySide, min(1, size.width / 1200))
    }
}
