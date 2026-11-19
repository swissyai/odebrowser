import SwiftUI
import XCTest

@testable import Ode

/// Ode's own prompts take the current Space's accent from the roles its
/// window draws with, and the label on that accent always reads.
final class SpaceAccentColorsTests: XCTestCase {
    private func accent(
        _ inputs: SpaceColorInputs, _ scheme: ColorScheme, increasedContrast: Bool = false
    ) -> SpaceAccentColors {
        SpaceAccentColors(roles: nil, inputs: inputs, colorScheme: scheme, increasedContrast: increasedContrast)
    }

    /// Every preset, in both appearances and with Increase Contrast, keeps
    /// at least 4.5:1 between a primary button's label and its fill.
    func testTheLabelOnEverySpacesAccentReadsAtFourAndAHalfToOne() throws {
        var table: [String] = []
        for preset in SpaceColorPreset.all {
            for scheme in [ColorScheme.light, .dark] {
                for increased in [false, true] {
                    let roles = try XCTUnwrap(
                        accent(preset.inputs, scheme, increasedContrast: increased).roles)
                    let ratio = OKLCHColor.contrast(roles.labelOnSolid, roles.accentSolid)
                    XCTAssertGreaterThanOrEqual(ratio, 4.5, "\(preset.name) \(scheme) increased \(increased)")
                    table.append(
                        "\(preset.name) \(scheme == .dark ? "dark" : "light")\(increased ? " increased" : ""): "
                            + String(format: "%.2f", ratio))
                }
            }
        }
        print("Label on accent:\n" + table.joined(separator: "\n"))
    }

    func testOdesOwnAccentReadsWhereNoSpaceReaches() {
        func srgb(_ components: OdeColorComponents) -> SIMD3<Double> {
            SIMD3(Double(components.red), Double(components.green), Double(components.blue)) / 255
        }
        let light = OKLCHColor.contrast(srgb: SIMD3(1, 1, 1), srgb(OdeBrandTheme.accentLightComponents))
        let dark = OKLCHColor.contrast(srgb: SIMD3(0.06, 0.06, 0.08), srgb(OdeBrandTheme.accentDarkComponents))
        XCTAssertGreaterThanOrEqual(light, 4.5)
        XCTAssertGreaterThanOrEqual(dark, 4.5)
        XCTAssertNil(SpaceAccentColors(roles: nil, inputs: nil, colorScheme: .light, increasedContrast: false).roles)
    }

    /// A dark prompt over a light Space's page takes the same Space's accent
    /// worked out for dark, not Ode's blue.
    func testASurfaceInTheOtherAppearanceStillTakesTheSpacesAccent() throws {
        let inputs = SpaceColorPreset.violet.inputs
        let lightRoles = SpaceColorRoles(inputs, colorScheme: .light, increasedContrast: false)
        let dark = SpaceAccentColors(roles: lightRoles, inputs: inputs, colorScheme: .dark, increasedContrast: false)
        let roles = try XCTUnwrap(dark.roles)
        XCTAssertEqual(roles.colorScheme, .dark)
        XCTAssertEqual(
            roles.accentSolid.hue, SpaceColorRoles(inputs, colorScheme: .dark, increasedContrast: false).accentSolid.hue
        )
        let light = SpaceAccentColors(roles: lightRoles, inputs: inputs, colorScheme: .light, increasedContrast: false)
        XCTAssertEqual(light.roles?.colorScheme, .light)
    }

    /// Two Spaces of different colors give their prompts different accents.
    func testDifferentSpacesGiveDifferentAccents() throws {
        let green = try XCTUnwrap(accent(SpaceColorPreset.green.inputs, .light).roles)
        let violet = try XCTUnwrap(accent(SpaceColorPreset.violet.inputs, .light).roles)
        XCTAssertGreaterThan(abs(green.accentSolid.hue - violet.accentSolid.hue), 60)
    }
}
