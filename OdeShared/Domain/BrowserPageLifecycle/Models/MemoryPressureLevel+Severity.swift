extension MemoryPressureLevel: Comparable {
    // MARK: - Actions - Ordering

    /// Ordered by severity, so an escalation is `critical > warning`.
    static func < (lhs: MemoryPressureLevel, rhs: MemoryPressureLevel) -> Bool {
        lhs.severity < rhs.severity
    }

    // MARK: - Actions - Eviction

    /// How many eligible hidden tabs to evict at this pressure level: every
    /// eligible tab under critical pressure or when `aggressive` is true
    /// (such as Efficiency Mode), and half (at least one) on a warning so
    /// memory is reclaimed immediately without discarding the entire working
    /// set on a mild squeeze.
    func hiddenTabEvictionCount(eligibleCount: Int, aggressive: Bool = false) -> Int {
        guard eligibleCount > 0 else { return 0 }
        if releasesActiveTransientPages || aggressive {
            return eligibleCount
        }
        return max(1, (eligibleCount + 1) / 2)
    }
}
