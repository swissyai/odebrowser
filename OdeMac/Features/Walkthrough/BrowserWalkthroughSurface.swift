import SwiftUI

/// Step 1: the whole window is the material, with the heading, its line, the
/// two keys, Skip and two figures. When the person's own chord opens the
/// Command Bar the words fade, the keys sink flush, the figures react once,
/// and the surface melts away from the live window. Nothing slides.
struct BrowserWalkthroughSurface: View {
    // MARK: - Types

    /// The answer's timings, in milliseconds from the chord.
    private enum Answer {
        static let wordsFade = 300.0
        static let keysSinkAt = 520.0
        static let keysSink = 420.0
        static let surfaceFadeAt = 650.0
        static let surfaceFade = 500.0
        static let secondFigureDelay = 70.0
        static let reducedAt = 300.0
        static let reduced = 100.0
    }

    // MARK: - Variables

    let walkthrough: BrowserWalkthrough
    let size: CGSize

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.odeSoftReduceMotion) private var reduceMotionOverride

    private var reduceMotion: Bool { reduceMotionOverride ?? systemReduceMotion }

    var body: some View {
        let palette = OdeSoftPalette.resolve(colorScheme)
        let since: Date? = {
            if case .answering(let since) = walkthrough.handover { return since }
            return nil
        }()
        TimelineView(.animation(paused: since == nil)) { context in
            let k = since.map { context.date.timeIntervalSince($0) * 1000 } ?? -1
            surface(palette: palette, k: k)
        }
    }

    // MARK: - Drawing

    private func surface(palette: OdeSoftPalette, k: Double) -> some View {
        let scale = BrowserWalkthroughMetrics.scale(for: size)
        let rm = reduceMotion
        let words = 1 - (rm ? Self.tween(k, 0, Answer.reduced) : Self.tween(k, 0, Answer.wordsFade))
        let gone =
            rm
            ? Self.tween(k, Answer.reducedAt, Answer.reduced)
            : Self.tween(k, Answer.keysSinkAt, Answer.keysSink, curve: Self.easeDown)
        let fade =
            rm
            ? Self.tween(k, Answer.reducedAt, Answer.reduced)
            : Self.tween(k, Answer.surfaceFadeAt, Answer.surfaceFade, curve: Self.easeDown)
        return ZStack {
            Rectangle().fill(palette.ground)
            figures(k: k)
            logo(palette: palette, scale: scale)
            progress(palette: palette, scale: scale)
            centre(palette: palette, scale: scale, words: words, gone: gone)
            skip(palette: palette, scale: scale)
                .opacity(words)
        }
        .frame(width: size.width, height: size.height)
        .opacity(1 - fade)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(walkthrough.state.progressDescription))
    }

    private func centre(palette: OdeSoftPalette, scale: CGFloat, words: Double, gone: Double) -> some View {
        let step = BrowserWalkthroughStep.pressCommandT
        let side = BrowserWalkthroughMetrics.keySide * scale
        return VStack(spacing: 0) {
            BrowserWalkthroughHeading(text: step.heading, size: 46 * scale, ink: palette.ink)
                .frame(height: 56 * scale)
                .opacity(words)
            if let line = step.line {
                Text(line)
                    .font(.system(size: 19 * scale))
                    .foregroundStyle(palette.inkSecondary)
                    .frame(height: 24 * scale)
                    .padding(.top, 2 * scale)
                    .opacity(words)
            }
            HStack(spacing: BrowserWalkthroughMetrics.keyGap * scale) {
                ForEach(step.keys, id: \.self) { key in
                    OdeSoftKey(
                        legend: key.legend, name: key.name, tint: key.isModifier ? .modifier : .key, side: side,
                        isDown: walkthrough.mirror.isDown(key), gone: gone)
                }
            }
            .padding(.top, 24 * scale)
            .accessibilityElement(children: .contain)
        }
        // The block sits 29 points above the middle at full size.
        .offset(y: -29 * scale)
    }

    private func logo(palette: OdeSoftPalette, scale: CGFloat) -> some View {
        HStack(spacing: 10 * scale) {
            OdeMark()
                .frame(width: 40 * (336.0 / 318.0) * scale, height: 40 * scale)
            Text(verbatim: "Ode")
                .font(OdeTypography.walkthroughDisplay(42 * scale, weight: 760))
                .kerning(-0.045 * 42 * scale)
                .foregroundStyle(palette.ink)
                .offset(y: -1 * scale)
        }
        .frame(height: 44 * scale)
        .padding(.top, 44 * scale)
        .padding(.leading, 40 * scale)
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .accessibilityHidden(true)
    }

    private func progress(palette: OdeSoftPalette, scale: CGFloat) -> some View {
        BrowserWalkthroughProgress(done: walkthrough.state.done, palette: palette)
            .padding(.top, 21 * scale)
            .frame(width: size.width, height: size.height, alignment: .top)
            .accessibilityHidden(true)
    }

    private func skip(palette: OdeSoftPalette, scale: CGFloat) -> some View {
        BrowserWalkthroughSkipButton(palette: palette, size: 15 * scale) { walkthrough.skip() }
            .padding(.top, 46 * scale)
            .padding(.trailing, 32 * scale)
            .frame(width: size.width, height: size.height, alignment: .topTrailing)
    }

    /// The beret figure at the lower left facing in, the friend in a cap at
    /// the lower right mirrored to face in, both sized from the window's
    /// height (0.27 of the drawing at 800 points tall) and cut by its lower edge.
    private func figures(k: Double) -> some View {
        let height = size.height / 800
        return ZStack {
            BrowserWalkthroughFigure(
                image: "OdeWalkthroughManBeret", canvas: CGSize(width: 660, height: 829), mirrored: false,
                lean: reduceMotion ? 0 : Self.lean(k)
            )
            .frame(width: 660 * 0.27 * height, height: 829 * 0.27 * height)
            .offset(x: 24 * height, y: 28 * height)
            .frame(width: size.width, height: size.height, alignment: .bottomLeading)
            BrowserWalkthroughFigure(
                image: "OdeWalkthroughCurlsCap", canvas: CGSize(width: 745, height: 871), mirrored: true,
                lean: reduceMotion ? 0 : -Self.lean(k - Answer.secondFigureDelay)
            )
            .frame(width: 745 * 0.27 * height, height: 871 * 0.27 * height)
            .offset(x: -(24 - 72 * 0.27) * height, y: 28 * height)
            .frame(width: size.width, height: size.height, alignment: .bottomTrailing)
        }
        .accessibilityHidden(true)
    }

    // MARK: - Timing

    static let easeDown = UnitCurve.bezier(
        startControlPoint: UnitPoint(x: 0.3, y: 0), endControlPoint: UnitPoint(x: 0.2, y: 1))
    static let odeEase = UnitCurve.bezier(
        startControlPoint: UnitPoint(x: 0.2, y: 0.9), endControlPoint: UnitPoint(x: 0.25, y: 1))
    static let backEase = UnitCurve.bezier(
        startControlPoint: UnitPoint(x: 0.4, y: 0), endControlPoint: UnitPoint(x: 0.2, y: 1))

    /// How far a change starting `start` ms in and lasting `duration` ms has got at `t`.
    static func tween(_ t: Double, _ start: Double, _ duration: Double, curve: UnitCurve? = nil) -> Double {
        if t <= start { return 0 }
        if t >= start + duration { return 1 }
        let progress = (t - start) / duration
        return curve.map { $0.value(at: progress) } ?? progress
    }

    /// A figure's single reaction: 250 ms to the pose, held 300 ms, 350 ms back.
    static func lean(_ k: Double) -> Double {
        if k <= 0 { return 0 }
        if k < 250 { return odeEase.value(at: k / 250) }
        if k < 550 { return 1 }
        if k < 900 { return 1 - backEase.value(at: (k - 550) / 350) }
        return 0
    }
}

/// A fitted figure, drawn from its file at its own proportions. A lean of 1
/// tips it 2 degrees about its feet and lifts it 4 points.
struct BrowserWalkthroughFigure: View {
    let image: String
    let canvas: CGSize
    let mirrored: Bool
    let lean: Double

    var body: some View {
        Image(decorative: image, bundle: nil)
            .resizable()
            .interpolation(.high)
            .aspectRatio(canvas, contentMode: .fit)
            .scaleEffect(x: mirrored ? -1 : 1, y: 1)
            .rotationEffect(.degrees(2 * lean), anchor: .bottom)
            .offset(y: -4 * abs(lean))
    }
}

/// A step's heading in Bricolage Grotesque, with "⌘T" set in the text face.
struct BrowserWalkthroughHeading: View {
    let text: String
    let size: CGFloat
    let ink: Color
    var weight: Double = 720
    var kerningRatio: CGFloat = -0.035

    var body: some View {
        let chord = "⌘T"
        let label: Text = {
            guard text.hasSuffix(chord) else {
                return Text(text)
                    .font(OdeTypography.walkthroughDisplay(size, weight: weight))
                    .kerning(kerningRatio * size)
            }
            let words = String(text.dropLast(chord.count))
            return Text(words)
                .font(OdeTypography.walkthroughDisplay(size, weight: weight))
                .kerning(kerningRatio * size)
                + Text(chord)
                .font(.system(size: size, weight: .semibold))
                .kerning(-0.01 * size)
        }()
        label
            .foregroundStyle(ink)
            .multilineTextAlignment(.center)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Skip, as quiet words in the material: no button chrome and no focus ring.
struct BrowserWalkthroughSkipButton: View {
    let palette: OdeSoftPalette
    let size: CGFloat
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("Skip")
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(palette.inkSecondary)
                .padding(.horizontal, 16)
                .frame(minHeight: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .accessibilityLabel(Text("Skip"))
        .accessibilityIdentifier("walkthrough-skip")
    }
}
