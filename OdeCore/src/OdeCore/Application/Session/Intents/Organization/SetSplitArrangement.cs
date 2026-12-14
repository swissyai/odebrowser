using OdeCore.Application;

namespace OdeCore.Contracts;

/// Chooses the pane layout of a split of two or more tabs.
public sealed record SetSplitArrangement(Guid WorkspaceId, Guid SpaceId, Guid GroupId, SplitArrangement Arrangement)
    : SessionIntent(WorkspaceId) {
    #region Actions - Session

    internal override SessionEdit? Edit(NativeSessionAuthority workspace, SessionTurn turn) =>
        workspace.Identifying(turn.Basis, SpaceId, GroupId, turn.Now,
            group => group with { Arrangement = Arrangement },
            (group, changedAt) => group with { ArrangementModifiedAt = changedAt });

    #endregion
}
