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

    private struct ResidentEntry {
        let resource: any BrowserIntelligenceResidentResource
        var evictionTask: Task<Void, Never>?
    }

    // MARK: - Static Variables

    static let shared = BrowserIntelligencePackLifecycle()
    static let defaultIdleTimeout: Duration = .seconds(60)
    static let defaultLowPowerIdleTimeout: Duration = .seconds(15)

    // MARK: - Variables

    private let idleTimeout: Duration
    private let lowPowerIdleTimeout: Duration
    private let isLowPowerMode: @Sendable () -> Bool
    private var resident: [BrowserIntelligencePackID: ResidentEntry] = [:]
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

    /// Returns the resident resource for `packID` or loads it via `loader`,
    /// resetting the idle eviction timer on every access.
    func acquire<Resource: BrowserIntelligenceResidentResource>(
        _ packID: BrowserIntelligencePackID,
        loader: @Sendable () async throws -> Resource
    ) async throws -> Resource {
        if let existing = resident[packID]?.resource as? Resource {
            scheduleEviction(for: packID)
            return existing
        }
        let loaded = try await loader()
        resident[packID]?.evictionTask?.cancel()
        resident[packID]?.resource.release()
        resident[packID] = ResidentEntry(resource: loaded, evictionTask: nil)
        scheduleEviction(for: packID)
        return loaded
    }

    func isLoaded(_ packID: BrowserIntelligencePackID) -> Bool {
        resident[packID] != nil
    }

    /// Releases the loaded resource for `packID` immediately.
    func evict(_ packID: BrowserIntelligencePackID) {
        guard let entry = resident.removeValue(forKey: packID) else { return }
        entry.evictionTask?.cancel()
        entry.resource.release()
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
            for packID in resident.keys {
                scheduleEviction(for: packID)
            }
        }
    }

    private func scheduleEviction(for packID: BrowserIntelligencePackID) {
        resident[packID]?.evictionTask?.cancel()
        let timeout = isLowPowerMode() ? lowPowerIdleTimeout : idleTimeout
        resident[packID]?.evictionTask = Task { [weak self] in
            do {
                try await Task.sleep(for: timeout)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            await self?.evict(packID)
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
