using OdeCore.Application;

namespace OdeCore.Contracts;

/// Records whether copying or sharing a link strips known tracking parameters.
public sealed record SetCleanCopiedLinks(Guid WorkspaceId, bool CleanCopiedLinks) : SessionIntent(WorkspaceId) {
    #region Actions - Session

    internal override SessionEdit? Edit(NativeSessionAuthority workspace, SessionTurn turn) {
        workspace.RequirePreferenceOwner();
        return workspace.Preferred(turn.Basis, (turn.Basis.AppPreferences ?? AppPreferences.Default)
            with { CleanCopiedLinks = CleanCopiedLinks });
    }

    #endregion
}
