import Foundation

/// Decides when an idle Space profile may be released from its engine:
/// only after the profile has had no shown Space, no live pages, and no
/// active background work continuously for the grace period.
struct BrowserIdleProfileReleaseSchedule {
    // MARK: - Types

    struct ProfileState: Equatable, Sendable {
        let profileID: UUID
        let isShown: Bool
        let hasLivePages: Bool
        let hasActiveWork: Bool

        var isIdle: Bool {
            !isShown && !hasLivePages && !hasActiveWork
        }
    }

    // MARK: - Static Variables

    static let defaultGracePeriod: TimeInterval = 5 * 60
    static let efficiencyModeGracePeriod: TimeInterval = 60

    // MARK: - Variables

    private(set) var idleSince: [UUID: Date] = [:]
    private(set) var trackedProfiles: Set<UUID> = []

    // MARK: - Actions

    /// Records that `profileID` holds live engine state eligible for later
    /// idle release.
    mutating func noteLoaded(_ profileID: UUID) {
        trackedProfiles.insert(profileID)
    }

    /// Records that `profileID` was released so it is not re-released until
    /// loaded again.
    mutating func noteReleased(_ profileID: UUID) {
        trackedProfiles.remove(profileID)
        idleSince.removeValue(forKey: profileID)
    }

    /// Evaluates `states` at `now` and returns the profile IDs that have
    /// remained idle for at least the grace period (5 minutes normally, or
    /// 1 minute when `efficiencyMode` is true).
    mutating func profilesToRelease(
        among states: [ProfileState],
        at now: Date,
        efficiencyMode: Bool = false
    ) -> [UUID] {
        let gracePeriod = efficiencyMode ? Self.efficiencyModeGracePeriod : Self.defaultGracePeriod
        let presentIDs = Set(states.map(\.profileID))
        idleSince = idleSince.filter { presentIDs.contains($0.key) }
        trackedProfiles = trackedProfiles.intersection(presentIDs)

        var ready: [UUID] = []
        for state in states {
            if state.hasLivePages {
                trackedProfiles.insert(state.profileID)
            }
            if !state.isIdle {
                idleSince.removeValue(forKey: state.profileID)
                continue
            }
            guard trackedProfiles.contains(state.profileID) else { continue }
            let start = idleSince[state.profileID] ?? now
            idleSince[state.profileID] = start
            if now.timeIntervalSince(start) >= gracePeriod {
                ready.append(state.profileID)
                trackedProfiles.remove(state.profileID)
                idleSince.removeValue(forKey: state.profileID)
            }
        }
        return ready
    }
}
