import SwiftUI

/// A key drawn in the soft material, which follows the real key: at rest it
/// is raised out of the ground in the ground's colour; held, it sinks and
/// fills with a light tint, blue for Command and Option and coral for every
/// other key, and its legend sinks 1.5 points. Only light changes: a raised
/// layer and a sunk layer, each drawn once, cross-fade by opacity.
struct OdeSoftKey: View {
    // MARK: - Types

    enum Tint {
        /// Command and Option.
        case modifier
        /// Every other key.
        case key
    }

    enum Timing {
        static let down = Animation.timingCurve(0.3, 0, 0.2, 1, duration: 0.16)
        static let up = Animation.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.42)
        static let reduced = Animation.linear(duration: 0.1)

        static func animation(down: Bool, reduceMotion: Bool) -> Animation {
            reduceMotion ? reduced : down ? self.down : up
        }
    }

    // MARK: - Variables

    let legend: String
    /// What VoiceOver reads, such as "Command".
    let name: String
    let tint: Tint
    let side: CGFloat
    let isDown: Bool
    /// How far the key has sunk flush into the surface, from 0 to 1, when the
    /// surface takes it back after its step.
    var gone: Double = 0

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.odeSoftIncreasedContrast) private var increasedContrast
    @Environment(\.odeSoftReduceMotion) private var reduceMotionOverride

    private var reduceMotion: Bool { reduceMotionOverride ?? systemReduceMotion }
    /// Increase Contrast draws a 1 point ink outline on every key, the only outline anywhere.
    private var outlined: Bool { increasedContrast ?? (contrast == .increased) }

    var body: some View {
        let palette = OdeSoftPalette.resolve(colorScheme)
        let colours = tint == .modifier ? palette.modifierTint : palette.keyTint
        let radius = side * 0.21
        let keep = 1 - gone
        let shape = RoundedRectangle(cornerRadius: radius, style: .circular)
        ZStack {
            OdeSoftSurface(relief: .raised, cornerRadius: radius, shortSide: side)
                .opacity((isDown ? 0 : 1) * keep)
            pressedFace(colours: colours, palette: palette, radius: radius)
                .opacity((isDown ? 1 : 0) * keep)
            legendText(colour: palette.legend, lit: palette.lit, shade: palette.shade)
                .opacity((isDown ? 0 : 1) * keep)
                .offset(y: isDown ? 1.5 : 0)
            legendText(colour: colours.legend, lit: colours.lit, shade: colours.shade)
                .opacity((isDown ? 1 : 0) * keep)
                .offset(y: isDown ? 1.5 : 0)
            if outlined {
                shape.strokeBorder(palette.ink, lineWidth: 1)
                    .opacity(keep)
            }
        }
        .frame(width: side, height: side)
        .zIndex(isDown ? 1 : 0)
        .animation(Timing.animation(down: isDown, reduceMotion: reduceMotion), value: isDown)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(name))
        .accessibilityAddTraits(isDown ? .isSelected : [])
    }

    // MARK: - Drawing

    /// The tint with its two inner shadows worked out from it, fading into the
    /// ground at the rim.
    private func pressedFace(colours: OdeSoftPalette.Tint, palette: OdeSoftPalette, radius: CGFloat) -> some View {
        let depth = OdeSoftDepth(shortSide: side)
        let rim = palette.rimFade
        // Bottom to top: the face, the lit edge, the shade, then the rim fade,
        // the order a CSS box shadow list stacks them in.
        return ZStack {
            RoundedRectangle(cornerRadius: radius, style: .circular).fill(colours.face)
            OdeSoftInnerShadow(
                cornerRadius: radius, color: colours.lit, offset: CGSize(width: -depth.offset, height: -depth.offset),
                blur: depth.blur, spread: 0)
            OdeSoftInnerShadow(
                cornerRadius: radius, color: colours.shade, offset: CGSize(width: depth.offset, height: depth.offset),
                blur: depth.blur, spread: 0)
            OdeSoftInnerShadow(
                cornerRadius: radius, color: palette.ground,
                offset: CGSize(width: side * rim.x, height: side * rim.y),
                blur: side * rim.blur, spread: side * rim.spread)
        }
    }

    private func legendText(colour: Color, lit: Color, shade: Color) -> some View {
        let isWord = legend.count > 2
        let size = isWord ? max(13, side * 0.2) : side * 0.37
        let font = Font.system(size: size, weight: isWord ? .medium : .regular)
        // Engraved: a lit line under the legend and a shade line over it.
        return ZStack {
            Text(legend).font(font).foregroundStyle(shade).offset(y: -1)
            Text(legend).font(font).foregroundStyle(lit).offset(y: 1)
            Text(legend).font(font).foregroundStyle(colour)
        }
        .accessibilityHidden(true)
    }
}
