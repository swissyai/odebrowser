import SwiftUI

/// The palette card's light in the brand color of the provider or scope it
/// searches. Entering a provider or colored scope blooms smoothly around the
/// outside of the entire Command Bar card (``BrowserSearchProviderBloom``) and
/// settles into a clean exterior-only halo around the card perimeter so the
/// typing surface and pill wording stay crisp. Reduce Motion skips the entry
/// bloom while keeping the calm exterior halo; Reduce Transparency and Increase
/// Contrast draw no blur and a strong edge instead.
struct BrowserSearchProviderGlow: ViewModifier {
    let brandColor: BrandColor?
    let triggerKey: String?
    /// The card's outline, which the light follows as the card morphs.
    let shape: RoundedRectangle

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    init(provider: SearchProvider?, shape: RoundedRectangle) {
        self.brandColor = provider?.color
        self.triggerKey = provider?.name
        self.shape = shape
    }

    init(color: BrandColor?, triggerKey: String?, shape: RoundedRectangle) {
        self.brandColor = color
        self.triggerKey = triggerKey
        self.shape = shape
    }

    static func activeColor(provider: SearchProvider?, scope: PaletteScope?) -> BrandColor? {
        provider?.color ?? scope?.color
    }

    static func activeTrigger(provider: SearchProvider?, scope: PaletteScope?) -> String? {
        if let provider { return provider.name }
        guard scope?.color != nil else { return nil }
        return scope?.name
    }

    static func showsBlur(reduceTransparency: Bool, contrast: ColorSchemeContrast) -> Bool {
        !reduceTransparency && contrast != .increased
    }

    static func showsExteriorHalo(
        color: BrandColor?, reduceTransparency: Bool, contrast: ColorSchemeContrast
    ) -> Bool {
        color != nil && showsBlur(reduceTransparency: reduceTransparency, contrast: contrast)
    }

    static func exteriorHaloOpacity(for colorScheme: ColorScheme) -> Double {
        colorScheme == .dark ? 0.42 : 0.28
    }

    func body(content: Content) -> some View {
        let showsBlur = Self.showsBlur(reduceTransparency: reduceTransparency, contrast: contrast)
        let showsHalo = Self.showsExteriorHalo(
            color: brandColor, reduceTransparency: reduceTransparency, contrast: contrast)
        let color = brandColor?.color
        let shape = shape
        content
            .background {
                ZStack {
                    shape.stroke(showsHalo ? (color ?? .clear) : .clear, lineWidth: 8)
                        .padding(-4)
                        .blur(radius: 14)
                    shape.stroke(showsHalo ? (color ?? .clear) : .clear, lineWidth: 14)
                        .padding(-8)
                        .blur(radius: 26)
                }
                .opacity(showsHalo ? Self.exteriorHaloOpacity(for: colorScheme) : 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .animation(
                    OdeMotion.surface.unlessReducingMotion(reduceMotion), value: showsHalo ? brandColor : nil)
            }
            .background {
                if showsBlur, !reduceMotion {
                    if let heldMoment = BrowserSearchProviderBloom.heldMoment {
                        BrowserSearchProviderBloomLight(
                            shape: shape, color: color, frame: BrowserSearchProviderBloom.frame(at: heldMoment))
                    } else {
                        // Always present, so a change of provider plays the
                        // keyframes; with no provider it draws nothing.
                        Color.clear
                            .keyframeAnimator(
                                initialValue: BrowserSearchProviderBloom.Frame.rest, trigger: triggerKey
                            ) { _, frame in
                                BrowserSearchProviderBloomLight(shape: shape, color: color, frame: frame)
                            } keyframes: { _ in
                                BrowserSearchProviderBloom.keyframes
                            }
                    }
                }
            }
            .overlay {
                if let color {
                    shape.strokeBorder(
                        showsBlur
                            ? color.mix(with: .primary, by: 0.2).opacity(BrowserSearchProviderBloom.edgeOpacity)
                            : Color.primary,
                        lineWidth: showsBlur ? 1 : 1.5
                    )
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
    }
}

/// Entering a search provider: a burst of its blurred brand color blooms out
/// around the outside of the whole card, swelling smoothly with an ease-out,
/// then settling into the card's exterior halo by ``duration``.
enum BrowserSearchProviderBloom {
    struct Frame: Equatable, Sendable {
        /// How strong the color is, from 0 to 1.
        var strength: Double
        /// How far past the card's edge the color reaches, in points.
        var spread: Double

        static let rest = Frame(strength: 0, spread: 0)
    }

    static let duration: TimeInterval = 0.95
    /// A moment to hold the bloom at, in seconds after it starts, for the
    /// test harness to capture; nil plays it as it happens.
    @MainActor static var heldMoment: TimeInterval?
    /// The color's opacity at full strength.
    static let peakOpacity = 0.72
    /// The blur at no spread, which grows with the spread.
    static let baseBlur: CGFloat = 14
    /// The brand line left on the card's edge.
    static let edgeOpacity = 0.5

    @KeyframesBuilder<Frame>
    static var keyframes: some Keyframes<Frame> {
        KeyframeTrack(\.strength) {
            LinearKeyframe(1, duration: 0.22, timingCurve: .easeOut)
            LinearKeyframe(0.88, duration: 0.13)
            LinearKeyframe(0, duration: 0.60, timingCurve: .easeIn)
        }
        KeyframeTrack(\.spread) {
            LinearKeyframe(15, duration: 0.28, timingCurve: .easeOut)
            LinearKeyframe(24, duration: 0.67, timingCurve: .easeOut)
        }
    }

    /// The bloom `time` seconds after it starts.
    static func frame(at time: TimeInterval) -> Frame {
        KeyframeTimeline(initialValue: Frame.rest) { keyframes }.value(time: time)
    }
}

/// One frame of the bloom: the card's outline grown by the spread, stroked
/// around the outside perimeter in the brand color and blurred behind the card.
private struct BrowserSearchProviderBloomLight: View {
    let shape: RoundedRectangle
    let color: Color?
    let frame: BrowserSearchProviderBloom.Frame

    var body: some View {
        if let color, frame.strength > 0 {
            shape.stroke(color, lineWidth: max(8, frame.spread * 0.75))
                .padding(-frame.spread * 0.5)
                .blur(radius: BrowserSearchProviderBloom.baseBlur + frame.spread / 2)
                .opacity(frame.strength * BrowserSearchProviderBloom.peakOpacity)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}
