import SwiftUI

/// The soft material's colours: one ground every soft element is made of, a
/// lit edge and a shade that make a shape rise or sink in it, and the two
/// tints a key takes only while it is pressed.
struct OdeSoftPalette: Equatable {
    // MARK: - Types

    /// A pressed key's colours: its face, and the lit edge, shade and legend
    /// worked out from that face.
    struct Tint: Equatable {
        let face: Color
        let lit: Color
        let shade: Color
        let legend: Color
    }

    // MARK: - Variables

    let ground: Color
    let lit: Color
    let shade: Color
    /// Engraved key legends: the ground darkened, or lightened in dark, to 4.5 to 1.
    let legend: Color
    let ink: Color
    let inkSecondary: Color
    /// A progress mark not yet reached.
    let mark: Color
    /// Command and Option.
    let modifierTint: Tint
    /// Every other key.
    let keyTint: Tint
    /// How the tint fades into the ground at a pressed key's rim, which the
    /// two appearances draw differently.
    let rimFade: RimFade
    /// Soft shade shadow for a surface floating over another ground.
    let floatingShadow: Color
    let isDark: Bool

    /// The inner shadow that fades a pressed key's tint into the ground at
    /// its rim, in fractions of the key's side.
    struct RimFade: Equatable {
        let x: CGFloat
        let y: CGFloat
        let blur: CGFloat
        let spread: CGFloat
    }

    // MARK: - Static Variables

    static let light = OdeSoftPalette(
        ground: Color(softHex: 0xEEECE6),
        lit: Color(softHex: 0xFFFFFF),
        shade: Color(softHex: 0xCAC9C4),
        legend: Color(softHex: 0x6B6A67),
        ink: Color(softHex: 0x111113),
        inkSecondary: Color(softHex: 0x5D5D66),
        mark: Color(softHex: 0x111113).opacity(0.16),
        modifierTint: Tint(
            face: Color(softHex: 0xB7C2FA), lit: Color(softHex: 0xD2DFFF), shade: Color(softHex: 0x9BA5D4),
            legend: Color(softHex: 0x4C5168)),
        keyTint: Tint(
            face: Color(softHex: 0xF8C3BF), lit: Color(softHex: 0xFFE0DB), shade: Color(softHex: 0xD3A6A2),
            legend: Color(softHex: 0x6B5452)),
        rimFade: RimFade(x: 0, y: 0, blur: 0.07, spread: 0.012),
        floatingShadow: Color(softHex: 0x14183C).opacity(0.18),
        isDark: false
    )

    static let dark = OdeSoftPalette(
        ground: Color(softHex: 0x303036),
        lit: Color(softHex: 0x484851),
        shade: Color(softHex: 0x1D1D20),
        legend: Color(softHex: 0x98989A),
        ink: Color(softHex: 0xF4F4F5),
        inkSecondary: Color(softHex: 0xA1A1AA),
        mark: Color.white.opacity(0.14),
        modifierTint: Tint(
            face: Color(softHex: 0x495486), lit: Color(softHex: 0x54619B), shade: Color(softHex: 0x3E4872),
            legend: Color(softHex: 0xC8CCDB)),
        keyTint: Tint(
            face: Color(softHex: 0x7D4E4D), lit: Color(softHex: 0x905959), shade: Color(softHex: 0x6A4242),
            legend: Color(softHex: 0xDBCECE)),
        rimFade: RimFade(x: 0.015, y: 0.03, blur: 0.08, spread: 0.005),
        floatingShadow: Color.black.opacity(0.45),
        isDark: true
    )

    // MARK: - Static Functions

    static func resolve(_ colorScheme: ColorScheme) -> OdeSoftPalette {
        colorScheme == .dark ? .dark : .light
    }
}

/// How far a soft shape stands out of the ground, or sinks into it: an
/// offset of 8 percent of its short side and a blur of three times that,
/// never under 3 and 8 points so small shapes stay soft.
struct OdeSoftDepth: Equatable {
    let offset: CGFloat
    /// The blur as a CSS box shadow states it; a SwiftUI shadow's radius is half of it.
    let blur: CGFloat

    init(shortSide: CGFloat) {
        offset = max(3, shortSide * 0.08)
        blur = max(8, shortSide * 0.24)
    }

    var radius: CGFloat { blur / 2 }
}

extension EnvironmentValues {
    /// Increase Contrast for the soft material when a window decides it
    /// rather than the system, as an offscreen window being checked does.
    @Entry var odeSoftIncreasedContrast: Bool? = nil
    /// Reduce Motion for the soft material, decided the same way.
    @Entry var odeSoftReduceMotion: Bool? = nil
}

extension Color {
    /// An sRGB colour from 0xRRGGBB, as the material's tokens are written.
    init(softHex hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}
