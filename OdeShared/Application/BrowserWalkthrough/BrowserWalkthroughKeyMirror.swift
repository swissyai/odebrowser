import Foundation
import Observation

/// Which of the shown keys are down. The on-screen keys follow the person's
/// real keys; the hint plays through its own set, so a hint draws the same
/// press but is never the person's action.
@Observable
@MainActor
final class BrowserWalkthroughKeyMirror {
    // MARK: - Types

    /// One moment of a hint: a key going down or up, so long after the hint starts.
    struct HintEvent: Equatable {
        let key: BrowserWalkthroughKey
        let isDown: Bool
        let at: TimeInterval
    }

    // MARK: - Static Variables

    /// How long a step waits without its action before the keys play it once.
    static let hintDelay: TimeInterval = 10

    // MARK: - Variables

    private(set) var held: Set<BrowserWalkthroughKey> = []
    private(set) var hinted: Set<BrowserWalkthroughKey> = []
    /// When each key last changed, for measuring how closely the keys follow.
    @ObservationIgnored private(set) var changes: [(key: BrowserWalkthroughKey, isDown: Bool, at: Date)] = []
    @ObservationIgnored private var hintTasks: [Task<Void, Never>] = []

    // MARK: - Lookups

    func isDown(_ key: BrowserWalkthroughKey) -> Bool {
        held.contains(key) || hinted.contains(key)
    }

    // MARK: - Actions - Real keys

    /// The modifier keys now down, from a modifier change. A modifier going up
    /// also releases the keys held with it, whose key-up the system may not
    /// send while Command is down.
    func modifiersChanged(command: Bool, option: Bool) {
        set(.command, down: command)
        set(.option, down: option)
        if !command && !option {
            for key in held where !key.isModifier { set(key, down: false) }
        }
    }

    func keyDown(_ key: BrowserWalkthroughKey) {
        set(key, down: true)
    }

    func keyUp(_ key: BrowserWalkthroughKey) {
        set(key, down: false)
    }

    /// Lets go of every key, as when the window stops receiving keys.
    func releaseAll() {
        for key in held { set(key, down: false) }
        cancelHint()
    }

    private func set(_ key: BrowserWalkthroughKey, down: Bool) {
        guard held.contains(key) != down else { return }
        if down { held.insert(key) } else { held.remove(key) }
        changes.append((key, down, Date()))
        if changes.count > 64 { changes.removeFirst(changes.count - 64) }
    }

    // MARK: - Actions - Hint

    /// The press a hint plays for `keys`: each goes down 120 ms after the one
    /// before, the last is held 200 ms, then they come up in reverse, 80 ms
    /// apart. For Command and T: down at 0 and 120 ms, up at 320 and 400 ms.
    static func hintScript(for keys: [BrowserWalkthroughKey]) -> [HintEvent] {
        guard !keys.isEmpty else { return [] }
        var events: [HintEvent] = []
        for (index, key) in keys.enumerated() {
            events.append(HintEvent(key: key, isDown: true, at: Double(index) * 0.12))
        }
        let lastDown = Double(keys.count - 1) * 0.12
        for (index, key) in keys.reversed().enumerated() {
            events.append(HintEvent(key: key, isDown: false, at: lastDown + 0.2 + Double(index) * 0.08))
        }
        return events
    }

    /// Plays the press once by itself. It changes only what the keys draw.
    func playHint(_ keys: [BrowserWalkthroughKey]) {
        cancelHint()
        for event in Self.hintScript(for: keys) {
            hintTasks.append(
                Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(Int(event.at * 1000)))
                    guard !Task.isCancelled, let self else { return }
                    if event.isDown { self.hinted.insert(event.key) } else { self.hinted.remove(event.key) }
                })
        }
    }

    func cancelHint() {
        for task in hintTasks { task.cancel() }
        hintTasks = []
        hinted = []
    }
}
