import Foundation
import Observation

/// Tracks whether Efficiency Mode is active from the person's preference and
/// macOS Low Power Mode, notifying page runtimes when the effective state
/// changes.
@Observable
@MainActor
final class BrowserEfficiencyModeMonitor {
    // MARK: - Types

    private struct Observer {
        weak var owner: AnyObject?
        let handler: @MainActor (Bool) -> Void
    }

    // MARK: - Static Variables

    static let shared = BrowserEfficiencyModeMonitor()

    // MARK: - Variables

    private let defaults: UserDefaults
    private let notificationCenter: NotificationCenter
    private let isLowPowerModeEnabled: @MainActor () -> Bool

    @ObservationIgnored private var notificationTokens: [any NSObjectProtocol] = []
    @ObservationIgnored private var observers: [Observer] = []

    private(set) var mode: EfficiencyModePreference
    private(set) var systemLowPowerMode: Bool

    var isActive: Bool {
        switch mode {
        case .automatic: systemLowPowerMode
        case .on: true
        case .off: false
        }
    }

    // MARK: - Initializers

    init(
        defaults: UserDefaults = .standard,
        notificationCenter: NotificationCenter = .default,
        isLowPowerModeEnabled: @escaping @MainActor () -> Bool = {
            ProcessInfo.processInfo.isLowPowerModeEnabled
        }
    ) {
        self.defaults = defaults
        self.notificationCenter = notificationCenter
        self.isLowPowerModeEnabled = isLowPowerModeEnabled
        mode = EfficiencyModePreference.resolve(defaults.string(forKey: EfficiencyModePreference.key))
        systemLowPowerMode = isLowPowerModeEnabled()

        let powerToken = notificationCenter.addObserver(
            forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: nil
        ) { [weak self] _ in
            Self.runOnMainActor { self?.refreshPowerState() }
        }
        let defaultsToken = notificationCenter.addObserver(
            forName: UserDefaults.didChangeNotification, object: defaults, queue: nil
        ) { [weak self] _ in
            Self.runOnMainActor { self?.refreshPreference() }
        }
        notificationTokens = [powerToken, defaultsToken]
    }

    isolated deinit {
        for token in notificationTokens {
            notificationCenter.removeObserver(token)
        }
    }

    // MARK: - Actions - Observation

    func observe(_ owner: AnyObject, handler: @escaping @MainActor (Bool) -> Void) {
        observers = observers.filter { $0.owner != nil }
        observers.append(Observer(owner: owner, handler: handler))
    }

    // MARK: - Actions - Updates

    func setMode(_ newMode: EfficiencyModePreference) {
        defaults.set(newMode.rawValue, forKey: EfficiencyModePreference.key)
        refreshPreference()
    }

    func refreshPowerState() {
        let wasActive = isActive
        systemLowPowerMode = isLowPowerModeEnabled()
        notifyIfChanged(from: wasActive)
    }

    func refreshPreference() {
        let wasActive = isActive
        mode = EfficiencyModePreference.resolve(defaults.string(forKey: EfficiencyModePreference.key))
        notifyIfChanged(from: wasActive)
    }

    private func notifyIfChanged(from wasActive: Bool) {
        let active = isActive
        guard active != wasActive else { return }
        observers = observers.filter { $0.owner != nil }
        for observer in observers {
            observer.handler(active)
        }
    }

    nonisolated private static func runOnMainActor(_ work: @escaping @MainActor () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated(work)
        } else {
            Task { @MainActor in
                work()
            }
        }
    }
}
