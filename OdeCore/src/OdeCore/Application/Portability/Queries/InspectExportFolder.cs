using OdeCore.Application;

namespace OdeCore.Contracts;

/// Compares the newest readable export in `Folder` against the workspace's
/// Spaces without changing anything locally. Returns an empty diff with
/// `HasChanges == false` when the folder has no dated exports or matches
/// `LastAppliedExportName`.
///
/// Refused with `SpaceLocked` while any of the workspace's Spaces is locked,
/// `ArchiveTooLarge` or `ArchiveInvalid` when a dated export cannot be read.
public sealed record InspectExportFolder(
    Guid WorkspaceId,
    string Folder,
    string? LastAppliedExportName = null,
    DateTimeOffset? LocalBaselineAt = null) : Query<ExportFolderDiff> {
    #region Variables

    /// Only reading the session holds the lock; reading the folder runs off-lock.
    internal override bool AnsweredUnderLock => false;

    #endregion

    #region Actions - Answering

    internal override ExportFolderDiff Answer(OdeApp app) {
        SessionState session;
        lock (app.Gate) {
            session = app.Device.Workspace(WorkspaceId).Exported();
        }
        return ExportFolderMerge.Inspect(session, Folder, LastAppliedExportName, LocalBaselineAt);
    }

    #endregion
}
