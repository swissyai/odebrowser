using OdeCore.Application;
using OdeCore.Domain;

namespace OdeCore.Contracts;

/// Archives the open tabs named by `TabIds` in one atomic turn, keeping all
/// pinned, saved, and Start Page tabs intact. Every archived tab carries the
/// turn's timestamp with `ArchiveReason.Closed`, so `RestoreTabSet` or
/// `ReopenClosedTab` restores the exact set together. Refused with
/// `SpaceLocked` for a locked Space, `CurrentTabsOnly` if any named tab is
/// pinned or saved, and `NoCurrentTabs` when `TabIds` names no open tab.
public sealed record ArchiveTabs(Guid WorkspaceId, Guid WindowId, Guid SpaceId, IReadOnlyList<Guid> TabIds)
    : SessionIntent(WorkspaceId) {
    #region Variables

    /// Collections are owned when constructed or replaced on a copy.
    public IReadOnlyList<Guid> TabIds {
        get;
        init => field = [.. value];
    } = [.. TabIds];

    #endregion

    #region Actions - Session

    internal override SessionEdit? Edit(NativeSessionAuthority workspace, SessionTurn turn) {
        var space = workspace.Editable(turn.Basis, SpaceId);
        var requested = TabIds.Distinct().ToArray();
        if (requested.Length == 0) throw new Rejected(new NoCurrentTabs(space.Id));
        var edited = BrowserTabCollection.Restore(space);
        var followUp = new WindowFollowUp(workspace.IssuingWindow(WindowId));
        var shown = followUp.Window?.Tab(space.Id);
        var fallback = followUp.FallbackAfterDismissing(space.Id, shown ?? Guid.Empty,
            space.Tabs.Where(tab => !requested.Contains(tab.Id)).Select(tab => tab.Id).ToHashSet());
        var selected = edited.DismissTabs(requested, shown, fallback, turn.Now, deleting: false, ensureSelection: true,
            resetArchivePlacement: false);
        edited.PruneSplitMetadata();
        followUp.ShowTab(space.Id, selected);
        return new(turn.Basis.Replacing(edited.Capture(space)), SyncStaging.Batch, followUp);
    }

    #endregion

    #region Actions - Equality

    public bool Equals(ArchiveTabs? other) => ReferenceEquals(this, other) || other is not null
        && WorkspaceId == other.WorkspaceId
        && WindowId == other.WindowId
        && SpaceId == other.SpaceId
        && TabIds.SequenceEqual(other.TabIds);

    public override int GetHashCode() => HashCode.Combine(WorkspaceId, WindowId, SpaceId, TabIds.Count);

    #endregion
}
