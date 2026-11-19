import SwiftUI

/// How a soft shape sits in the ground: raised out of it, sunk into it, flush
/// when it is the surface itself, or floating over another ground without a lit
/// edge.
enum OdeSoftRelief: Equatable {
    case raised
    case sunk
    case flush
    case floating
}

/// One soft shape made of the ground: its shape exists only because one edge
/// catches light and the opposite edge falls into shade. Raised casts the
/// shade down and right and the lit edge up and left; sunk draws the same two
/// inside it; flush draws neither. No outline, hairline or second colour.
struct OdeSoftSurface: View {
    let relief: OdeSoftRelief
    let cornerRadius: CGFloat
    /// The short side the depth is worked out from.
    let shortSide: CGFloat
    /// The ground, when it is not the material's own (a Space's colour).
    var ground: Color?
    var lit: Color?
    var shade: Color?

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = OdeSoftPalette.resolve(colorScheme)
        let face = ground ?? palette.ground
        let light = lit ?? palette.lit
        let dark = shade ?? palette.shade
        let depth = OdeSoftDepth(shortSide: shortSide)
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .circular)
        switch relief {
        case .raised:
            // Two fills of the same shape and colour, each casting one
            // shadow, so neither shadow falls on the other.
            ZStack {
                shape.fill(face)
                    .shadow(color: light, radius: depth.radius, x: -depth.offset, y: -depth.offset)
                shape.fill(face)
                    .shadow(color: dark, radius: depth.radius, x: depth.offset, y: depth.offset)
            }
        case .sunk:
            ZStack {
                shape.fill(face)
                OdeSoftInnerShadow(
                    cornerRadius: cornerRadius, color: light,
                    offset: CGSize(width: -depth.offset, height: -depth.offset), blur: depth.blur, spread: 0)
                OdeSoftInnerShadow(
                    cornerRadius: cornerRadius, color: dark,
                    offset: CGSize(width: depth.offset, height: depth.offset), blur: depth.blur, spread: 0)
            }
        case .flush:
            shape.fill(face)
        case .floating:
            // An element draws the lit edge only when it sits on its own ground.
            shape.fill(face)
                .shadow(color: palette.floatingShadow, radius: 16, x: 0, y: 10)
        }
    }
}

/// An inner shadow with a spread, which SwiftUI's own inner shadow lacks: the
/// colour fills everything outside the shape moved by `offset` and grown
/// inward by `spread`, blurred and kept inside the shape. Drawn once; a
/// press only changes the opacity of the layer holding it.
struct OdeSoftInnerShadow: View {
    let cornerRadius: CGFloat
    let color: Color
    let offset: CGSize
    /// The blur as a CSS box shadow states it.
    let blur: CGFloat
    let spread: CGFloat
    /// The SwiftUI blur radius for each point of `blur`, matching CSS's blur
    /// (twice the Gaussian standard deviation).
    var blurScale: CGFloat = 0.5

    var body: some View {
        // Canvas applies the Gaussian blur inside Core Graphics so both the
        // window server and offscreen layer renders draw the soft inner edge.
        Canvas { context, size in
            let frame = CGRect(origin: .zero, size: size)
            context.clip(to: RoundedRectangle(cornerRadius: cornerRadius, style: .circular).path(in: frame))
            context.drawLayer { layer in
                layer.addFilter(.blur(radius: blur * blurScale))
                let margin = blur * 2 + abs(offset.width) + abs(offset.height) + spread + 4
                let hole = frame.offsetBy(dx: offset.width, dy: offset.height).insetBy(dx: spread, dy: spread)
                var path = Path()
                path.addRect(frame.insetBy(dx: -margin, dy: -margin))
                if hole.width > 0, hole.height > 0 {
                    path.addRoundedRect(
                        in: hole,
                        cornerSize: CGSize(
                            width: max(0, cornerRadius - spread), height: max(0, cornerRadius - spread)),
                        style: .circular)
                }
                layer.fill(path, with: .color(color), style: FillStyle(eoFill: true))
            }
        }
        .allowsHitTesting(false)
    }
}
