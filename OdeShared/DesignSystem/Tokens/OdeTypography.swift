import CoreText
import SwiftUI

/// Dynamic Type-aware roles for Ode's own surfaces.
///
/// Ode sets everything in the system font, except the walkthrough's display
/// headings which use Bricolage Grotesque. Headings elsewhere are the system
/// face at a heavier weight rather than a second, decorative face.
enum OdeTypography {
    // MARK: - Types

    private final class BundleToken {}

    // MARK: - Static Variables

    /// The system UI font, by the name Core Text resolves to it.
    static let displayFontName = ".AppleSystemUIFont"
    static let sansFontName = ".AppleSystemUIFont"
    /// Display lines carry weight, not ornament.
    static let displayWeight: Font.Weight = .semibold

    private static let walkthroughDisplayFamilyName = "Bricolage Grotesque 96pt ExtraBold"
    private static let registerWalkthroughDisplayFonts: Void = {
        let bundles = [Bundle.main, Bundle(for: BundleToken.self)]
        for resource in ["bricolage-latin", "bricolage-latin-ext"] {
            if let url = bundles.lazy.compactMap({ $0.url(forResource: resource, withExtension: "woff2") }).first {
                CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            }
        }
    }()

    static let controlTitle = Font.body.weight(.medium)
    static let metadata = Font.caption
    static let compactMetadata = Font.caption2
    static let badge = Font.caption2.monospaced().weight(.semibold)

    /// Display text that scales with Dynamic Type against `style`.
    static func display(_ size: CGFloat, relativeTo style: Font.TextStyle) -> Font {
        .custom(displayFontName, size: size, relativeTo: style).weight(displayWeight)
    }

    /// Display text at a fixed size, for layouts whose line breaks are composed
    /// by hand (the onboarding wizard).
    static func display(_ size: CGFloat) -> Font {
        .custom(displayFontName, size: size).weight(displayWeight)
    }

    /// Bricolage Grotesque as a Core Text font at `size` and variable `weight`,
    /// or `nil` if the bundled font files could not be registered.
    static func walkthroughDisplayCTFont(_ size: CGFloat, weight: Double = 720) -> CTFont? {
        _ = registerWalkthroughDisplayFonts
        let variation: [NSNumber: Any] = [
            NSNumber(value: 0x7767_6874): min(800, max(200, weight)),
            NSNumber(value: 0x6F70_737A): min(96, max(12, Double(size))),
        ]
        let descriptor = CTFontDescriptorCreateWithAttributes(
            [
                kCTFontFamilyNameAttribute: walkthroughDisplayFamilyName,
                kCTFontVariationAttribute: variation,
            ] as CFDictionary)
        let font = CTFontCreateWithFontDescriptor(descriptor, size, nil)
        guard (CTFontCopyFamilyName(font) as String) == walkthroughDisplayFamilyName else {
            return nil
        }
        return font
    }

    /// Bricolage Grotesque at `size` and variable `weight` for walkthrough
    /// headings and wordmark.
    static func walkthroughDisplay(_ size: CGFloat, weight: Double = 720) -> Font {
        guard let font = walkthroughDisplayCTFont(size, weight: weight) else {
            return .system(size: size, weight: .bold)
        }
        return Font(font)
    }

    /// Text at `size` that grows with the person's text size, against the
    /// system style of about that size.
    static func sans(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .custom(sansFontName, size: size, relativeTo: textStyle(near: size)).weight(weight)
    }

    /// The system text style closest to `size` on the Mac, which a custom
    /// size scales against.
    static func textStyle(near size: CGFloat) -> Font.TextStyle {
        switch size {
        case ..<10.5: .caption
        case ..<11.5: .subheadline
        case ..<12.5: .callout
        case ..<14.5: .body
        case ..<16.5: .title3
        case ..<21.5: .title2
        case ..<25.5: .title
        default: .largeTitle
        }
    }

    // MARK: - Named display roles

    /// Title of a single page or pane inside a Ode-authored flow.
    static let displayPageSize: CGFloat = 24
    /// Heading that opens a group of rows inside a pane.
    static let displaySectionSize: CGFloat = 17

    static var displayPage: Font { display(displayPageSize, relativeTo: .title2) }
    static var displaySection: Font { display(displaySectionSize, relativeTo: .title3) }
}
