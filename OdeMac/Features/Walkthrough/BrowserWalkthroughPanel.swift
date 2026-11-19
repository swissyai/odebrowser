import SwiftUI

/// The soft raised panel for the steps done in the live window: the progress
/// marks, the heading, its line, the keys and Skip, in one shape of the
/// material, kept in the window's lower right where none of steps 2 to 4
/// needs the room. A new step's words fade in over 200 ms.
struct BrowserWalkthroughPanel: View {
    let walkthrough: BrowserWalkthrough
    let step: BrowserWalkthroughStep
    let scale: CGFloat

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.odeSoftReduceMotion) private var reduceMotionOverride

    private var reduceMotion: Bool { reduceMotionOverride ?? systemReduceMotion }

    var body: some View {
        let palette = OdeSoftPalette.resolve(colorScheme)
        let width = 420 * scale
        VStack(spacing: 0) {
            BrowserWalkthroughProgress(done: walkthrough.state.done, palette: palette)
                .accessibilityLabel(Text(walkthrough.state.progressDescription))
            VStack(spacing: 0) {
                BrowserWalkthroughHeading(text: step.heading, size: 26 * scale, ink: palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 18 * scale)
                if let line = step.line {
                    Text(line)
                        .font(.system(size: 15 * scale))
                        .foregroundStyle(palette.inkSecondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 6 * scale)
                }
            }
            .id(step)
            .transition(.opacity.animation(reduceMotion ? .linear(duration: 0.1) : .easeOut(duration: 0.2)))
            if !step.keys.isEmpty {
                HStack(spacing: BrowserWalkthroughMetrics.keyGap * scale) {
                    ForEach(step.keys, id: \.self) { key in
                        OdeSoftKey(
                            legend: key.legend, name: key.name, tint: key.isModifier ? .modifier : .key,
                            side: BrowserWalkthroughMetrics.keySide * scale, isDown: walkthrough.mirror.isDown(key))
                    }
                }
                .padding(.top, 24 * scale)
                .accessibilityElement(children: .contain)
            }
            BrowserWalkthroughSkipButton(palette: palette, size: 13 * scale) { walkthrough.skip() }
                .padding(.top, 14 * scale)
        }
        .padding(.horizontal, 28 * scale)
        .padding(.top, 22 * scale)
        .padding(.bottom, 12 * scale)
        .frame(width: width)
        .background {
            GeometryReader { proxy in
                let short = min(proxy.size.width, proxy.size.height)
                OdeSoftSurface(relief: .floating, cornerRadius: short * 0.21, shortSide: short)
            }
        }
        .animation(reduceMotion ? .linear(duration: 0.1) : .easeOut(duration: 0.2), value: step)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("walkthrough-panel")
    }
}

/// Ten quiet marks, the done ones darker. No numerals.
struct BrowserWalkthroughProgress: View {
    let done: Int
    let palette: OdeSoftPalette

    var body: some View {
        HStack(spacing: 7) {
            ForEach(0..<BrowserWalkthroughStep.markCount, id: \.self) { index in
                Circle()
                    .fill(index < done ? palette.inkSecondary : palette.mark)
                    .frame(width: 6, height: 6)
            }
        }
        .accessibilityElement(children: .ignore)
    }
}
