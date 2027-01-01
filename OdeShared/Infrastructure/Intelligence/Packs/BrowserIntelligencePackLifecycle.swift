import Dispatch
import Foundation

// MARK: - Types

/// A resident CoreML model or semantic resource whose memory can be reclaimed
/// on idle timeout, Low Power Mode, or OS memory pressure.
protocol BrowserIntelligenceResidentResource: Sendable {
    func release()
}

/// Manages the live memory lifecycle of loaded on-device intelligence packs so
/// their idle RAM/VRAM footprint is strictly 0 MB.
///
/// Eviction rules:
/// - 60 seconds of inactivity under normal power mode.
/// - 15 seconds (or immediate upon entering Low Power Mode) while Low Power
///   Mode is active.
/// - Immediate eviction on macOS/iOS memory pressure `.warning` or `.critical`.
actor BrowserIntelligencePackLifecycle {
    // MARK: - Types

    private struct ResidentKey: Hashable, Sendable {
        let packID: BrowserIntelligencePackID
        let slot: String
    }

    private struct ResidentEntry {
        let resource: any BrowserIntelligenceResidentResource
        var evictionTask: Task<Void, Never>?
    }

    // MARK: - Static Variables

    static let shared = BrowserIntelligencePackLifecycle()
    static let defaultIdleTimeout: Duration = .seconds(60)
    static let defaultLowPowerIdleTimeout: Duration = .seconds(15)
    static let defaultSlot = "default"
    static let localLLMSlot = "local-llm"

    // MARK: - Variables

    private let idleTimeout: Duration
    private let lowPowerIdleTimeout: Duration
    private let isLowPowerMode: @Sendable () -> Bool
    private var resident: [ResidentKey: ResidentEntry] = [:]
    private var memoryPressureSource: (any DispatchSourceMemoryPressure)?
    private var powerStateObserver: (any NSObjectProtocol)?

    var loadedCount: Int { resident.count }

    // MARK: - Initializers

    init(
        idleTimeout: Duration = defaultIdleTimeout,
        lowPowerIdleTimeout: Duration = defaultLowPowerIdleTimeout,
        isLowPowerMode: @escaping @Sendable () -> Bool = { ProcessInfo.processInfo.isLowPowerModeEnabled },
        observeSystemEvents: Bool = true
    ) {
        self.idleTimeout = idleTimeout
        self.lowPowerIdleTimeout = lowPowerIdleTimeout
        self.isLowPowerMode = isLowPowerMode
        if observeSystemEvents {
            Task { await self.startSystemObservers() }
        }
    }

    isolated deinit {
        memoryPressureSource?.cancel()
        if let observer = powerStateObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    // MARK: - Actions - Residency

    /// Returns the resident resource for `(packID, slot)` or loads it via `loader`,
    /// resetting the idle eviction timer on every access.
    func acquire<Resource: BrowserIntelligenceResidentResource>(
        _ packID: BrowserIntelligencePackID,
        slot: String = defaultSlot,
        loader: @Sendable () async throws -> Resource
    ) async throws -> Resource {
        let key = ResidentKey(packID: packID, slot: slot)
        if let existing = resident[key]?.resource as? Resource {
            scheduleEviction(for: key)
            return existing
        }
        let loaded = try await loader()
        resident[key]?.evictionTask?.cancel()
        resident[key]?.resource.release()
        resident[key] = ResidentEntry(resource: loaded, evictionTask: nil)
        scheduleEviction(for: key)
        return loaded
    }

    func isLoaded(_ packID: BrowserIntelligencePackID, slot: String? = nil) -> Bool {
        if let slot {
            return resident[ResidentKey(packID: packID, slot: slot)] != nil
        }
        return resident.keys.contains { $0.packID == packID }
    }

    /// Releases every loaded resource slot for `packID` immediately.
    func evict(_ packID: BrowserIntelligencePackID) {
        let matchingKeys = resident.keys.filter { $0.packID == packID }
        for key in matchingKeys {
            evict(key: key)
        }
    }

    /// Releases the loaded resource for `(packID, slot)` immediately.
    func evict(_ packID: BrowserIntelligencePackID, slot: String) {
        evict(key: ResidentKey(packID: packID, slot: slot))
    }

    /// Releases every loaded resource immediately, bringing footprint to 0 MB.
    func evictAll() {
        let entries = resident
        resident.removeAll()
        for entry in entries.values {
            entry.evictionTask?.cancel()
            entry.resource.release()
        }
    }

    // MARK: - Actions - System Events

    /// Called on OS memory pressure `.warning` or `.critical`, or directly in tests.
    func handleMemoryPressure() {
        evictAll()
    }

    /// Called when power/efficiency mode changes: entering Low Power Mode evicts
    /// resident models immediately so battery stays protected.
    func handlePowerStateChange(isLowPower: Bool? = nil) {
        if isLowPower ?? isLowPowerMode() {
            evictAll()
        } else {
            for key in resident.keys {
                scheduleEviction(for: key)
            }
        }
    }

    private func evict(key: ResidentKey) {
        guard let entry = resident.removeValue(forKey: key) else { return }
        entry.evictionTask?.cancel()
        entry.resource.release()
    }

    private func scheduleEviction(for key: ResidentKey) {
        resident[key]?.evictionTask?.cancel()
        let timeout = isLowPowerMode() ? lowPowerIdleTimeout : idleTimeout
        resident[key]?.evictionTask = Task { [weak self] in
            do {
                try await Task.sleep(for: timeout)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            await self?.evict(key: key)
        }
    }

    private func startSystemObservers() {
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical], queue: .global(qos: .utility))
        source.setEventHandler { [weak self] in
            Task { await self?.handleMemoryPressure() }
        }
        source.resume()
        memoryPressureSource = source

        powerStateObserver = NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: nil
        ) { [weak self] _ in
            Task { await self?.handlePowerStateChange() }
        }
    }
}
