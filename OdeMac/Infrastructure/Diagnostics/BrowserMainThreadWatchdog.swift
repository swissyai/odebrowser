import AppKit
import Foundation

/// Measures how long Ode's main thread takes to run a small block, from a
/// thread of its own, once a second while Ode is the active app: a block that
/// waits ``BrowserHangLog/recorded`` or more is a hang, and `record` hears
/// when it began and how long it lasted. It reads no page and samples no
/// stack; it only times the main thread.
final class BrowserMainThreadWatchdog: @unchecked Sendable {
    // MARK: - Variables

    private let record: @Sendable (Date, TimeInterval) -> Void
    private let interval: TimeInterval
    private let followsActivation: Bool
    private let isInitiallyActive: @MainActor @Sendable () -> Bool
    private let condition = NSCondition()
    private var running = false
    private var paused = false
    private var checks = 0
    private var thread: Thread?
    private var observers: [any NSObjectProtocol] = []

    var checkCount: Int {
        withCondition { checks }
    }

    // MARK: - Initializers

    /// `followsActivation` pauses the watch while Ode is not the active app.
    init(
        interval: TimeInterval = 1, followsActivation: Bool = true,
        isInitiallyActive: @MainActor @Sendable @escaping () -> Bool = { NSApp.isActive },
        record: @escaping @Sendable (Date, TimeInterval) -> Void
    ) {
        self.interval = interval
        self.followsActivation = followsActivation
        self.isInitiallyActive = isInitiallyActive
        self.record = record
    }

    deinit { stop() }

    // MARK: - Actions - Running

    /// Starts watching, paused while Ode is not the active app.
    @MainActor
    func start() {
        let active = isInitiallyActive()
        let started: Bool = withCondition {
            guard !running else { return false }
            running = true
            paused = followsActivation && !active
            return true
        }
        guard started else { return }
        let center = NotificationCenter.default
        if followsActivation {
            observers = [
                center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: nil) {
                    [weak self] _ in self?.setPaused(false)
                },
                center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: nil) {
                    [weak self] _ in self?.setPaused(true)
                },
            ]
        }
        let thread = Thread { [weak self] in self?.watch() }
        thread.name = "Ode main thread watchdog"
        thread.qualityOfService = .utility
        self.thread = thread
        thread.start()
    }

    func stop() {
        withCondition {
            running = false
            condition.broadcast()
        }
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
    }

    private func setPaused(_ paused: Bool) {
        withCondition {
            guard self.paused != paused else { return }
            self.paused = paused
            condition.signal()
        }
    }

    private func withCondition<T>(_ body: () -> T) -> T {
        condition.lock()
        defer { condition.unlock() }
        return body()
    }

    private func watch() {
        while true {
            let step: (stillRunning: Bool, shouldPing: Bool) = withCondition {
                while running && paused {
                    condition.wait()
                }
                guard running else { return (false, false) }
                let until = Date(timeIntervalSinceNow: interval)
                while running && !paused && Date() < until {
                    _ = condition.wait(until: until)
                }
                guard running else { return (false, false) }
                guard !paused else { return (true, false) }
                checks &+= 1
                return (true, true)
            }
            guard step.stillRunning else { return }
            guard step.shouldPing else { continue }

            let sent = Date()
            let answered = DispatchSemaphore(value: 0)
            DispatchQueue.main.async { answered.signal() }
            answered.wait()
            let waited = Date().timeIntervalSince(sent)
            if waited >= BrowserHangLog.recorded { record(sent, waited) }
        }
    }
}
