import Foundation

/// When Efficiency Mode tightens background tab activity and sleeping-tab
/// delays: automatically whenever macOS Low Power Mode is on, always on, or
/// off. Only a choice the person stored overrides `automatic`.
enum EfficiencyModePreference: String, CaseIterable, Sendable {
    case automatic
    case on
    case off

    static let key = "crest.performance.efficiency-mode"
    static let defaultValue: Self = .automatic
    static let choices: [Self] = [.automatic, .on, .off]

    /// The stored preference for `rawValue`, falling back to `automatic` for
    /// unset or unrecognized values.
    static func resolve(_ rawValue: String?) -> Self {
        rawValue.flatMap(Self.init(rawValue:)) ?? defaultValue
    }
}
