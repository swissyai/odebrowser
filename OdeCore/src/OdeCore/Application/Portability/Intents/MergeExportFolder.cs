using System.Security.Cryptography;

using OdeCore.Application;
using OdeCore.Domain;

namespace OdeCore.Contracts;

/// Merges the browser-data file at `ExportPath` into the persistent workspace,
/// writing an automatic dated backup to `BackupFolder` before changing any
/// local state. Open tabs, local-only Spaces/items, passwords, cookies,
/// passkeys, and Boost scripts are never touched or auto-trusted.
///
/// Refused with `PersistentWorkspaceRequired` for any non-persistent
/// workspace, `SpaceLocked` while any Space is locked, `ExportFolderUnwritable`
/// when `BackupFolder` is invalid or unwritable, and `FileUnreadable`,
/// `ArchiveTooLarge`, `NotAnArchive`, `UnsupportedArchiveVersion`, or
/// `ArchiveInvalid` when `ExportPath` cannot be read.
public sealed record MergeExportFolder(
    Guid WorkspaceId,
    string ExportPath,
    string BackupFolder,
    DateTimeOffset? LocalBaselineAt = null) : SessionIntent(WorkspaceId) {
    #region Variables

    internal override bool ValidatesWholeSession => true;

    #endregion

    #region Actions - Session

    internal override SessionEdit? Edit(NativeSessionAuthority workspace, SessionTurn turn) {
        if (!workspace.Kind.KeepsAppPreferences) throw new Rejected(new PersistentWorkspaceRequired(WorkspaceId));
        _ = workspace.Exported();
        var (exportedAt, spaces, unapprovedScripts, digest, exportName) = ReadIncoming();
        var plan = ExportFolderMerge.Apply(turn.Basis, spaces, exportedAt, LocalBaselineAt, turn.Now, turn.Ids,
            ExportPath, exportName, digest, unapprovedScripts);
        return plan.MergedSession is { } next ? new(next, SyncStaging.Import) : null;
    }

    #endregion

    #region Actions - Routing

    internal override void Commit(OdeApp app, ChangeFeed changes) {
        if (string.IsNullOrWhiteSpace(BackupFolder) || !Path.IsPathFullyQualified(BackupFolder)) {
            throw new Rejected(new ExportFolderUnwritable());
        }
        var workspace = app.Device.Workspace(WorkspaceId);
        if (!workspace.Kind.KeepsAppPreferences) throw new Rejected(new PersistentWorkspaceRequired(WorkspaceId));
        var (session, history) = (workspace.Exported(), workspace.History);
        var (exportedAt, spaces, unapprovedScripts, digest, exportName) = ReadIncoming();
        var plan = ExportFolderMerge.Apply(session, spaces, exportedAt, LocalBaselineAt, app.Clock.Now,
            new SystemIdSource(), ExportPath, exportName, digest, unapprovedScripts);
        if (!plan.Diff.HasChanges) return;

        var documents = ExportFormat.All.Select(format => app.Portability.Export(session, format, history)).ToArray();
        _ = ExportFolder.Write(BackupFolder, documents, app.Portability.Clock.Now, TimeZoneInfo.Local);
        base.Commit(app, changes);
    }

    private (DateTimeOffset ExportedAt, IReadOnlyList<BrowserDataSpace> Spaces, int UnapprovedScripts, string Digest,
        string ExportName) ReadIncoming() {
        var dataPath = ExportFolder.ResolveBrowserDataPath(ExportPath);
        var contents = ImportFile.Read(dataPath, BrowserDataFile.MaximumBytes, new ArchiveTooLarge(), new FileUnreadable());
        var (exportedAt, spaces, unapprovedScripts) = BrowserDataFile.ReadWithMetadata(contents);
        string digest = Convert.ToHexString(SHA256.HashData(contents));
        string exportName = Directory.Exists(ExportPath)
            ? Path.GetFileName(ExportPath)
            : Path.GetFileName(Path.GetDirectoryName(dataPath) ?? dataPath);
        return (exportedAt, spaces, unapprovedScripts, digest, exportName);
    }

    #endregion
}
