import Foundation

/// The measurement system Language & Region names, which the core reads cups,
/// spoons, pints, gallons and tons in, sent at launch and whenever it changes.
@MainActor
enum BrowserMeasurementSystem {
    static func restore(into core: OdeCore) {
        send(to: core)
        _ = NotificationCenter.default.addObserver(
            forName: NSLocale.currentLocaleDidChangeNotification, object: nil, queue: .main
        ) { _ in MainActor.assumeIsolated { send(to: core) } }
    }

    nonisolated static func system(for locale: Locale) -> MeasurementSystem {
        switch locale.measurementSystem {
        case .us: .us
        case .uk: .uk
        default: .metric
        }
    }

    private static func send(to core: OdeCore) {
        _ = try? core.send(SetMeasurementSystem(system: system(for: .current)))
    }
}
