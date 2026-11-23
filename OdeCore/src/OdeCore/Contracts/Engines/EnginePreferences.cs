namespace OdeCore.Contracts;

/// The device's default, Space and website engine choices. Null follows the
/// composition's recommended default. They never become sync records.
public sealed record EnginePreferences(EngineKind? DefaultEngine, IReadOnlyList<SiteEngineRule> Rules,
    IReadOnlyList<SpaceEngineRule> SpaceRules) {
    #region Variables

    public IReadOnlyList<SiteEngineRule> Rules {
        get;
        init => field = [.. value];
    } = [.. Rules];

    public IReadOnlyList<SpaceEngineRule> SpaceRules {
        get;
        init => field = [.. value];
    } = [.. SpaceRules];

    #endregion

    #region Actions - Equality

    public bool Equals(EnginePreferences? other) => other is not null
        && DefaultEngine == other.DefaultEngine && Rules.SequenceEqual(other.Rules)
        && SpaceRules.SequenceEqual(other.SpaceRules);

    public override int GetHashCode() => HashCode.Combine(DefaultEngine, Rules.Count, SpaceRules.Count);

    #endregion
}
