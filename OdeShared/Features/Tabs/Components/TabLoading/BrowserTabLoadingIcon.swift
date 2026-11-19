import SwiftUI

extension EnvironmentValues {
    /// Whether the page of the tab a row or tile draws is loading now, as its
    /// engine says.
    @Entry var browserTabIsLoading = false
}

/// A tab's site icon, or while its page loads, a small spinner in the Space's
/// color in its place. A load shorter than the page line's delay never shows
/// the spinner, so a quick load does not make the icon flicker.
struct BrowserTabLoadingIcon<Icon: View>: View {
    let size: CGFloat
    @ViewBuilder let icon: () -> Icon

    @Environment(\.browserTabIsLoading) private var isLoading
    @Environment(\.spaceColorRoles) private var spaceColorRoles
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsSpinner = false

    var body: some View {
        ZStack {
            icon().opacity(showsSpinner ? 0 : 1)
            if showsSpinner {
                BrowserTabLoadingSpinner(color: spinnerColor, reduceMotion: reduceMotion)
                    .frame(width: size * 0.8, height: size * 0.8)
                    .transition(.opacity)
            }
        }
        .task(id: isLoading) {
            guard isLoading else {
                showsSpinner = false
                return
            }
            try? await Task.sleep(for: .seconds(BrowserLoadIndicator.appearDelay))
            guard !Task.isCancelled else { return }
            showsSpinner = isLoading
        }
        .accessibilityValue(showsSpinner ? Text("Loading") : Text(verbatim: ""))
    }

    /// The Space's accent as it reads on its sidebar, else Ode's.
    private var spinnerColor: Color {
        spaceColorRoles?.applying(in: colorScheme)?.accentText.color ?? OdeBrandTheme.accent
    }
}

/// Three quarters of a ring turning once a second; standing still under
/// Reduce Motion.
private struct BrowserTabLoadingSpinner: View {
    let color: Color
    let reduceMotion: Bool

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { context in
            let turn = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1)
            Circle()
                .trim(from: 0, to: 0.75)
                .stroke(color, style: StrokeStyle(lineWidth: 1.75, lineCap: .round))
                .rotationEffect(.degrees(turn * 360))
        }
        .accessibilityHidden(true)
        .accessibilityIdentifier("browser-tab-loading-spinner")
    }
}
