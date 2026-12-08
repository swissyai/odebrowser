import SwiftUI

/// A Space's appearance as a person edits it: its name, its color from the
/// Space presets or OKLCH controls, and its icon as an SF symbol, an emoji or a
/// letter.
struct BrowserSpaceIdentityEditor: View {
    // MARK: - Variables

    @Binding var name: String
    @Binding var symbol: String
    @Binding var branding: SpaceBranding
    var defersDetails = false
    /// Optional color look migrated from another browser, offered alongside Ode's
    /// presets so onboarding can default to OKLCH-tuned source colors while
    /// letting the person move away or return.
    var importedBranding: SpaceBranding? = nil
    var importedSourceTitle: String? = nil
    @State private var showsDetails = false
    @State private var showsCustomOKLCH = false

    // MARK: - Actions - Presentation

    var body: some View {
        VStack(alignment: .leading, spacing: OdeSpacing.extraExtraLarge) {
            nameGroup
            accentGroup
            if defersDetails {
                DisclosureGroup(isExpanded: $showsDetails) {
                    if showsDetails {
                        VStack(alignment: .leading, spacing: OdeSpacing.large) {
                            grainToggle
                            iconGroup
                        }
                        .padding(.top, OdeSpacing.medium)
                    }
                } label: {
                    Text("More options")
                        .font(.subheadline.weight(.medium))
                        .frame(minHeight: OdeLayout.minimumHitTarget)
                        .odeControlPointer()
                }
                #if os(iOS)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 4)
                    .background(
                        .ultraThinMaterial, in: RoundedRectangle(cornerRadius: OdeCornerScale.row, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: OdeCornerScale.row, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                    }
                #endif
            } else {
                grainToggle
                iconGroup
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("space-identity-editor")
        .onAppear {
            if !defersDetails, !isWearingImported, SpaceColorPreset.worn(by: branding) == nil {
                showsCustomOKLCH = true
            }
        }
    }

    // MARK: - Groups

    private var nameGroup: some View {
        VStack(alignment: .leading, spacing: OdeSpacing.small) {
            Text("Name").font(.subheadline.weight(.semibold))
            #if os(iOS)
                TextField("Space name", text: $name)
                    .textFieldStyle(.plain)
                    .font(.body)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .background(
                        .ultraThinMaterial, in: RoundedRectangle(cornerRadius: OdeCornerScale.row, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: OdeCornerScale.row, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("space-identity-name")
            #else
                TextField("Space name", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("space-identity-name")
            #endif
        }
    }

    private var swatchColumns: [GridItem] {
        #if os(iOS)
            Array(repeating: GridItem(.flexible(), spacing: OdeSpacing.small), count: 5)
        #else
            [GridItem(.adaptive(minimum: OdeLayout.minimumHitTarget), spacing: OdeSpacing.small)]
        #endif
    }

    private var accentGroup: some View {
        let imported = importedSwatchBranding
        return VStack(alignment: .leading, spacing: OdeSpacing.small) {
            HStack(alignment: .firstTextBaseline) {
                Text("Color").font(.subheadline.weight(.semibold))
                Spacer()
                Button(showsCustomOKLCH ? "Hide Custom Color" : "Custom Color") {
                    withAnimation(OdeMotion.selection) {
                        showsCustomOKLCH.toggle()
                    }
                }
                .buttonStyle(.plain)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .odeControlPointer()
                .accessibilityIdentifier("space-identity-oklch-toggle")
            }
            LazyVGrid(
                columns: swatchColumns,
                alignment: .leading, spacing: OdeSpacing.small
            ) {
                if let imported {
                    BrowserSpaceImportedColorDot(
                        branding: imported,
                        sourceTitle: importedSourceTitle,
                        isSelected: isWearingImported
                    ) {
                        wearImported(imported)
                    }
                }
                ForEach(SpaceColorPreset.all, id: \.self) { preset in
                    BrowserSpaceIdentityColorDot(
                        preset: preset, isSelected: !isWearingImported && isWorn(preset)
                    ) {
                        wear(preset)
                    }
                }
            }
            if isWearingImported {
                Text(importedCaption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if showsCustomOKLCH {
                BrowserSpaceOKLCHControls(branding: $branding)
                    .padding(.top, OdeSpacing.small)
            }
        }
    }

    private var importedCaption: LocalizedStringKey {
        if let importedSourceTitle, !importedSourceTitle.isEmpty {
            return "Matched from \(importedSourceTitle)"
        }
        return "Matched color"
    }

    private var grainToggle: some View {
        Toggle("Grain", isOn: grain)
            .odeControlPointer()
            .help("A fine grain over the Space's color, around the page and behind the sidebar")
            .accessibilityIdentifier("space-identity-grain")
    }

    /// Whether the Space's color wears a fine grain.
    private var grain: Binding<Bool> {
        Binding {
            branding.showsTexture
        } set: { isOn in
            $branding.editorUpdate {
                $0.showsTexture = isOn
                $0.hasCustomAppearance = true
            }
        }
    }

    private var iconGroup: some View {
        let glyph = BrowserSpaceGlyph(symbol: symbol)
        return BrowserIconCustomizationView(
            title: "Icon",
            currentEmoji: glyph.emoji,
            currentSystemSymbol: glyph.systemSymbol,
            currentLetter: glyph.letter,
            suggestionContext: name,
            setEmoji: { wearIcon(BrowserIconSymbol.symbol(forEmoji: $0)) },
            setSystemSymbol: { wearIcon($0) },
            setLetter: { letter in BrowserIconSymbol.symbol(forLetter: letter).map(wearIcon) }
        )
    }

    // MARK: - Choices

    private var importedSwatchBranding: SpaceBranding? {
        guard let importedBranding else { return nil }
        let oklch = importedBranding.migratedInOKLCH()
        return oklch.colorInputs.isTinted ? oklch : nil
    }

    private var isWearingImported: Bool {
        guard let imported = importedSwatchBranding else { return false }
        return branding.colors == imported.colors
    }

    /// Whether the Space wears `preset`: its color is nearer the preset's
    /// swatch than any other's, and close enough to read as it.
    private func isWorn(_ preset: SpaceColorPreset) -> Bool {
        SpaceColorPreset.worn(by: branding) == preset
    }

    private func wear(_ preset: SpaceColorPreset) {
        $branding.editorUpdate {
            $0.colors = ColorPalette(colors: [preset.swatch])
            $0.hasCustomAppearance = true
        }
    }

    private func wearImported(_ imported: SpaceBranding) {
        $branding.editorUpdate {
            $0.colors = imported.colors
            if imported.colors.colors.count > 1 {
                $0.themeMode = imported.themeMode
                $0.bannerPattern = imported.bannerPattern
                $0.gradientAngle = imported.gradientAngle
            }
            $0.hasCustomAppearance = true
        }
    }

    /// Gives the Space `symbol` as its icon, in the symbol icon style a Space
    /// stored with an emblem moves to.
    private func wearIcon(_ symbol: String) {
        self.symbol = symbol
        if branding.iconStyle != .simpleSymbol {
            $branding.editorUpdate {
                $0.iconStyle = .simpleSymbol
                $0.hasCustomAppearance = true
            }
        }
    }
}

/// The Space's migrated OKLCH swatch dot so the person can return after picking
/// another preset or adjusting OKLCH sliders.
private struct BrowserSpaceImportedColorDot: View {
    let branding: SpaceBranding
    let sourceTitle: String?
    let isSelected: Bool
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            swatchCircle
                .frame(width: 24, height: 24)
                .padding(3)
                .overlay {
                    Circle().strokeBorder(isSelected ? Color.primary : .clear, lineWidth: 2)
                }
                .frame(width: OdeLayout.minimumHitTarget, height: OdeLayout.minimumHitTarget)
                .contentShape(.rect)
        }
        .buttonStyle(OdeChromeButtonStyle())
        .help(helpText)
        .accessibilityLabel(Text(accessibilityTitle))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("space-identity-color-imported")
    }

    @ViewBuilder
    private var swatchCircle: some View {
        if branding.colors.colors.count > 1 {
            Circle().fill(
                LinearGradient(
                    colors: branding.colors.colors.map(\.color),
                    startPoint: .topLeading, endPoint: .bottomTrailing))
        } else {
            Circle().fill(branding.seedColor.color)
        }
    }

    private var accessibilityTitle: LocalizedStringResource {
        if let sourceTitle, !sourceTitle.isEmpty {
            return "From \(sourceTitle)"
        }
        return "Imported"
    }

    private var helpText: LocalizedStringKey {
        if let sourceTitle, !sourceTitle.isEmpty {
            return "From \(sourceTitle) (OKLCH)"
        }
        return "Imported color (OKLCH)"
    }
}

/// Continuous OKLCH hue and vividness sliders so any Space color can move freely
/// while keeping contrast-safe light and dark roles.
private struct BrowserSpaceOKLCHControls: View {
    @Binding var branding: SpaceBranding

    var body: some View {
        VStack(alignment: .leading, spacing: OdeSpacing.small) {
            HStack(spacing: OdeSpacing.medium) {
                Text("Hue")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 64, alignment: .leading)
                Slider(value: hueBinding, in: 0...360)
                    .tint(previewColor)
                    .accessibilityIdentifier("space-identity-oklch-hue")
            }
            .background(alignment: .bottom) {
                LinearGradient(
                    colors: Self.hueStops, startPoint: .leading, endPoint: .trailing
                )
                .frame(height: 2)
                .clipShape(.capsule)
                .padding(.leading, 72)
                .opacity(0.65)
                .allowsHitTesting(false)
            }
            HStack(spacing: OdeSpacing.medium) {
                Text("Vividness")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 64, alignment: .leading)
                Slider(value: vividnessBinding, in: 0...1)
                    .tint(previewColor)
                    .accessibilityIdentifier("space-identity-oklch-vividness")
            }
        }
    }

    private static let hueStops: [Color] = stride(from: 0.0, through: 360.0, by: 30.0).map {
        SpaceColorInputs.swatch(hue: $0, vividness: 1).color
    }

    private var inputs: SpaceColorInputs {
        branding.colorInputs
    }

    private var previewColor: Color {
        SpaceColorInputs.swatch(hue: inputs.hue, vividness: max(0.35, inputs.vividness)).color
    }

    private var hueBinding: Binding<Double> {
        Binding(
            get: { inputs.hue },
            set: { newHue in
                let vividness = inputs.isTinted && inputs.vividness > 0.05 ? inputs.vividness : 1
                updateOKLCH(hue: newHue, vividness: vividness)
            }
        )
    }

    private var vividnessBinding: Binding<Double> {
        Binding(
            get: { inputs.vividness },
            set: { newVividness in
                updateOKLCH(hue: inputs.hue, vividness: newVividness)
            }
        )
    }

    private func updateOKLCH(hue: Double, vividness: Double) {
        let swatch = SpaceColorInputs.swatch(hue: hue, vividness: vividness)
        $branding.editorUpdate {
            $0.colors = ColorPalette(colors: [swatch])
            $0.hasCustomAppearance = true
        }
    }
}

/// One preset as a round dot in its swatch color, ringed when it is worn.
private struct BrowserSpaceIdentityColorDot: View {
    // MARK: - Variables

    let preset: SpaceColorPreset
    let isSelected: Bool
    let select: () -> Void

    // MARK: - Actions - Presentation

    private var dotDiameter: CGFloat {
        #if os(iOS)
            30
        #else
            24
        #endif
    }

    var body: some View {
        Button(action: select) {
            Circle()
                .fill(preset.swatch.color)
                .frame(width: dotDiameter, height: dotDiameter)
                .padding(3)
                .overlay {
                    Circle().strokeBorder(isSelected ? Color.primary : .clear, lineWidth: 2)
                }
                .frame(width: OdeLayout.minimumHitTarget, height: OdeLayout.minimumHitTarget)
                .contentShape(.rect)
        }
        .buttonStyle(OdeChromeButtonStyle())
        .accessibilityLabel(Text(preset.title))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("space-identity-color-\(preset.name)")
    }
}
