import SwiftUI

extension EnvironmentValues {
    /// Whether the views draw on the Command Bar's selected row, whose
    /// secondary text matches the selection's contrast-safe ink.
    @Entry var commandPaletteRowIsSelected = false
    /// The active search provider or colored scope's brand color, which tints
    /// the selected row highlight in place of the Space's color.
    @Entry var commandPaletteBrandColor: BrandColor? = nil
}

/// Secondary text in the Command Bar: the panel's gray on a plain row, and
/// the selection's readable ink on the selected one. A hierarchical
/// `.secondary` would draw white at half strength there, under 3:1 at every hue.
struct BrowserCommandPaletteDetailStyle: ShapeStyle {
    func resolve(in environment: EnvironmentValues) -> Color.Resolved {
        guard environment.commandPaletteRowIsSelected else {
            return OdePanelDetailStyle().resolve(in: environment)
        }
        if let brandColor = environment.commandPaletteBrandColor {
            let fill = BrowserSearchProviderFill(brand: brandColor)
            return fill.textColor.opacity(0.82).resolve(in: environment)
        }
        let roles = BrowserCommandPaletteRowButtonStyle.roles(in: environment)
        return Color.white.opacity(roles.commandBarSecondaryLabelOpacity).resolve(in: environment)
    }
}

extension ShapeStyle where Self == BrowserCommandPaletteDetailStyle {
    /// Secondary text in the Command Bar, on plain and selected rows alike.
    static var paletteDetail: BrowserCommandPaletteDetailStyle { BrowserCommandPaletteDetailStyle() }
}

/// A palette row: the selected one filled with a deep tone of its Space's
/// color under white text, the rest plain.
struct BrowserCommandPaletteRowButtonStyle: ButtonStyle {
    let isSelected: Bool

    func makeBody(configuration: Configuration) -> some View {
        Row(label: configuration.label, isSelected: isSelected)
    }

    /// The roles the selected row is drawn from: the Space's, or a neutral
    /// Space's outside one, rather than the system accent, which may be too
    /// light for white text.
    nonisolated static func roles(in environment: EnvironmentValues) -> SpaceColorRoles {
        environment.spaceColorRoles?.applying(in: environment.colorScheme)
            ?? SpaceColorRoles(
                .graphite, colorScheme: environment.colorScheme,
                increasedContrast: environment.colorSchemeContrast == .increased)
    }

    private struct Row<Label: View>: View {
        let label: Label
        let isSelected: Bool

        @Environment(\.self) private var environment
        @Environment(\.colorSchemeContrast) private var contrast
        @Environment(\.browserChromeAppearance) private var chromeAppearance

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: chromeAppearance.cornerScale.row, style: .continuous)
            label
                .padding(.horizontal, BrowserCommandPaletteMetrics.rowHorizontalPadding)
                .frame(minHeight: BrowserCommandPaletteMetrics.resultRowHeight)
                .contentShape(.rect)
                .modifier(SelectedForeground(color: isSelected ? selectionTextColor : nil))
                .environment(\.commandPaletteRowIsSelected, isSelected)
                .background(
                    isSelected
                        ? selectionFill
                        : Color.primary.opacity(BrowserCommandPaletteMetrics.restingRowOpacity),
                    in: shape
                )
                .overlay {
                    // With Increase Contrast the selection also wears a ring
                    // in its label color, a cue beyond its fill.
                    if isSelected, contrast == .increased {
                        shape.strokeBorder(
                            selectionTextColor.opacity(0.9),
                            lineWidth: OdeInteractiveSurfaceMetrics.increasedContrastBorderWidth)
                    }
                }
        }

        /// The active provider or scope's brand fill when one is entered,
        /// otherwise the Space's hue solved deep enough for white text.
        private var selectionFill: Color {
            if let brandColor = environment.commandPaletteBrandColor {
                return BrowserSearchProviderFill(brand: brandColor).fillColor
            }
            return BrowserCommandPaletteRowButtonStyle.roles(in: environment).commandBarSelection.color
        }

        private var selectionTextColor: Color {
            if let brandColor = environment.commandPaletteBrandColor {
                return BrowserSearchProviderFill(brand: brandColor).textColor
            }
            return .white
        }
    }

    private struct SelectedForeground: ViewModifier {
        let color: Color?

        func body(content: Content) -> some View {
            if let color { content.foregroundStyle(color) } else { content }
        }
    }
}
