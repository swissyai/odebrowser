using System.Security.Cryptography;
using System.Text;

using OdeCore.Application;
using OdeCore.Domain;

namespace OdeCore.Contracts;

/// Starts deleting a Space as the deletion `OperationId` names, and saves
/// that before it returns. The Space and its profile stay exactly as they are
/// until `FinishDeletingSpace` removes them, which the platform sends once it
/// has erased the profile's data. Beginning again with the same operation, as
/// a relaunch does, changes nothing. The window that asked moves to the first
/// Space that stays, when it showed this one. A locked Space may be deleted,
/// except a primary that leads Sub-Spaces: it hands its group to
/// `NewPrimaryId`, one of them, or to the first when none is named, with the
/// group's records, which takes the group unlocked. The Space's pinned, saved
/// and open tabs go to the Archive of the Space that takes its place, as
/// tabs closed when the deletion began, where they can be reopened; a Space
/// that takes nothing in, being locked, leaves them to go with the Space.
public sealed record BeginDeletingSpace(Guid WorkspaceId, Guid WindowId, Guid SpaceId, Guid OperationId, Guid? NewPrimaryId = null)
    : SessionIntent(WorkspaceId) {
    #region Actions - Session

    /// Records the deletion, which leaves the Space as it is until it is
    /// removed. The window showing a Space that is going away moves to the
    /// first one that stays.
    internal override SessionEdit? Edit(NativeSessionAuthority workspace, SessionTurn turn) {
        workspace.RequireOwnedSpaces();
        var (space, pending) = workspace.Deleting(turn.Basis, SpaceId);
        if (pending is not null)
            return pending.Id == OperationId
                ? new(turn.Basis, SyncStaging.Withdrawal)
                : throw new Rejected(new WrongDeletionOperation(space.Id));
        SessionState.RequireRemovable(turn.Basis.Spaces.Count - turn.Basis.SpaceDeletions.Count);
        var basis = turn.Basis;
        Guid? successor = null;
        if (basis.Leads(space.Id)) {
            workspace.Editable(basis, space.Id);
            var group = basis.GroupOf(space.Id)!;
            var chosen = NewPrimaryId is { } named
                ? group.SubSpaces.FirstOrDefault(member => member.Id == named) ?? throw new Rejected(new InvalidNewPrimary(named))
                : group.SubSpaces[0];
            basis = basis.HandingOver(group, chosen, turn.Now);
            space = basis.KnownSpace(space.Id);
            successor = chosen.Id;
        }
        var next = basis with {
            SpaceDeletions = [.. basis.SpaceDeletions, basis.Deleting(space, OperationId) with { SuccessorId = successor }]
        };
        var heir = successor ?? next.Spaces.First(candidate => next.PendingDeletion(candidate.Id) is null).Id;
        next = Archiving(workspace, next, space, heir, OperationId, turn.Now);
        var followUp = new WindowFollowUp(workspace.IssuingWindow(WindowId));
        if (followUp.Window?.ShownSpaceId == space.Id) followUp.ShowSpace(heir);
        return new(next, SyncStaging.Withdrawal, followUp);
    }

    /// `basis` with `space`'s tabs in the Archive of `heir`, as tabs closed
    /// `now`, each an open tab again and out of its folders and splits, or
    /// `basis` as it is when `heir` is locked and takes nothing in. Start
    /// Pages, which hold nothing, are left out. Each archived copy takes an
    /// identity of its own, the same for the same deletion `operation`, so it
    /// never meets the tab it copies while that Space is still going, nor a
    /// Space brought back with the same tabs.
    private static SessionState Archiving(NativeSessionAuthority workspace, SessionState basis, SpaceState space,
        Guid heir, Guid operation, DateTimeOffset now) {
        SpaceState receiving;
        try {
            receiving = workspace.Editable(basis, heir);
        } catch (Rejected) {
            return basis;
        }
        var carried = space.Tabs.Where(tab => !tab.IsStartPage)
            .Select(tab => tab with { Id = CopyOf(operation, tab.Id), Placement = TabPlacement.Current })
            .Select(tab => tab with { FolderId = null, SplitGroupId = null, ParentTabId = null, SavedUrl = null })
            .Where(tab => receiving.ArchivedTabs.All(kept => kept.Tab.Id != tab.Id))
            .Select(tab => new ArchivedTabState(tab, now, ArchiveReason.Closed))
            .ToArray();
        return carried.Length == 0
            ? basis
            : basis.Replacing(receiving with { ArchivedTabs = [.. receiving.ArchivedTabs, .. carried] });
    }

    /// The identity the archived copy of tab `tabId` takes in deletion
    /// `operation`.
    internal static Guid CopyOf(Guid operation, Guid tabId) =>
        new(SHA256.HashData(Encoding.UTF8.GetBytes($"ode.removed-space-tab:{operation:N}:{tabId:N}")).AsSpan(0, 16));

    #endregion

    #region Actions - Routing

    /// The Sub-Space that takes over a deleted primary's group keeps the
    /// site choices the primary kept for it.
    internal override void Commit(OdeApp app, ChangeFeed changes) {
        base.Commit(app, changes);
        if (app.Device.Workspace(WorkspaceId).Current.PendingDeletion(SpaceId)?.SuccessorId is { } successor)
            app.Device.HandOverSitePermissions(SpaceId, successor, changes);
    }

    #endregion
}
