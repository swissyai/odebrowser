import SwiftUI

extension EnvironmentValues {
    /// The colors the Space whose roles reach these views is worked out from,
    /// so a surface drawn in another appearance than the window's, as a dark
    /// prompt over a light page, still takes that Space's accent.
    @Entry var spaceColorInputs: SpaceColorInputs? = nil

    /// The accent Ode's own prompts, panels and passing messages take here.
    var spaceAccent: SpaceAccentColors {
        SpaceAccentColors(
            roles: spaceColorRoles, inputs: spaceColorInputs, colorScheme: colorScheme,
            increasedContrast: colorSchemeContrast == .increased)
    }
}

/// The accent of a prompt, panel or message Ode draws itself: the current
/// Space's, taken from the role colors its window already draws with, so it
/// follows the Space the way the sidebar does; Ode's own blue where no
/// Space's roles reach, as in Settings.
///
/// `label` on `fill` keeps at least 5:1 in a Space (7:1 with Increase
/// Contrast), which the roles solve for by moving the fill's lightness until
/// the label reads; a Space too light or too dark to carry text gets the
/// stronger tone of its hue rather than a weaker label.
struct SpaceAccentColors: Equatable {
    // MARK: - Static Variables

    /// The label Ode's own blue carries in each appearance: white on the
    /// light blue, near-black on the lighter blue of dark grounds.
    static let odeLabelLight = Color.white
    static let odeLabelDark = Color(red: 0.06, green: 0.06, blue: 0.08)

    // MARK: - Variables

    /// What a primary button, a selected chip and a focus ring fill with.
    let fill: Color
    /// Text and symbols on `fill`.
    let label: Color
    /// The accent as text or a symbol on the surface itself, as a key icon.
    let text: Color
    /// The roles the colors came from, or nil for Ode's own.
    let roles: SpaceColorRoles?

    // MARK: - Initializers

    /// The accent for views in `colorScheme`: from `roles` where they are for
    /// that appearance, from `inputs` worked out afresh where the appearance
    /// changed beneath them, else Ode's own.
    init(
        roles: SpaceColorRoles?, inputs: SpaceColorInputs?, colorScheme: ColorScheme, increasedContrast: Bool
    ) {
        let applying =
            roles?.applying(in: colorScheme)
            ?? inputs.map { SpaceColorRoles($0, colorScheme: colorScheme, increasedContrast: increasedContrast) }
        guard let applying else {
            let dark = colorScheme == .dark
            fill = OdeBrandTheme.accent
            label = dark ? Self.odeLabelDark : Self.odeLabelLight
            text = OdeBrandTheme.accentText
            self.roles = nil
            return
        }
        fill = applying.accentSolid.color
        label = applying.labelOnSolid.color
        text = applying.accentText.color
        self.roles = applying
    }
}

/// A primary action in the current Space's accent: the fill, its readable
/// label, and a ring of the same accent around it while it has keyboard
/// focus. A destructive action keeps the system's red.
struct SpaceAccentButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        SpaceAccentButtonBody(configuration: configuration)
    }
}

private struct SpaceAccentButtonBody: View {
    let configuration: ButtonStyleConfiguration

    @Environment(\.spaceAccent) private var accent
    @Environment(\.controlSize) private var controlSize
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        let destructive = configuration.role == .destructive
        configuration.label
            .font(.body.weight(.medium))
            .foregroundStyle(destructive ? Color.white : accent.label)
            .padding(.horizontal, horizontalPadding)
            .frame(minHeight: minimumHeight)
            .background(Capsule(style: .continuous).fill(destructive ? Color.red : accent.fill))
            .overlay {
                if isFocused {
                    Capsule(style: .continuous)
                        .strokeBorder(destructive ? Color.red : accent.fill, lineWidth: 2)
                        .padding(-3)
                }
            }
            .opacity(isEnabled ? (configuration.isPressed ? 0.82 : 1) : 0.45)
            .contentShape(Capsule(style: .continuous))
    }

    private var minimumHeight: CGFloat {
        switch controlSize {
        case .mini: 18
        case .small: 22
        case .large: 32
        case .extraLarge: 38
        default: 28
        }
    }

    private var horizontalPadding: CGFloat {
        switch controlSize {
        case .mini, .small: 10
        case .large, .extraLarge: 16
        default: 13
        }
    }
}

extension ButtonStyle where Self == SpaceAccentButtonStyle {
    /// A primary action in the current Space's accent.
    static var spaceAccent: SpaceAccentButtonStyle { SpaceAccentButtonStyle() }
}

extension View {
    /// Draws this primary action in the current Space's accent, its focus
    /// ring included.
    func spaceAccentButton() -> some View {
        buttonStyle(.spaceAccent).focusEffectDisabled()
    }

    /// Tints this content's controls, links and symbols with the current
    /// Space's accent as text.
    func spaceAccentTint() -> some View {
        modifier(SpaceAccentTint())
    }
}

private struct SpaceAccentTint: ViewModifier {
    @Environment(\.spaceAccent) private var accent

    func body(content: Content) -> some View {
        content.tint(accent.text)
    }
}
