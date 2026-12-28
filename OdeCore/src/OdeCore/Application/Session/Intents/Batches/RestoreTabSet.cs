using OdeCore.Application;
using OdeCore.Domain;

namespace OdeCore.Contracts;

/// Restores a previewed set of archived tabs (`ArchivedTabIds`) and opens
/// history addresses (`Addresses`, assigned `OpenTabIds`) into `SpaceId` in
/// one atomic turn, skipping addresses already open in the Space. Preserves
/// existing current-tab folder and parent-child grouping for restored tabs.
/// Keeps the window's active non-Start-Page tab selected non-destructively,
/// focusing the first restored or opened tab only when the window showed no
/// tab or a Start Page. Refused with `SpaceLocked` for a locked Space,
/// `TabAlreadyExists` on a duplicate tab ID, or `TabLimitReached` /
/// `UnsupportedAddress` when an opened page violates Space limits or address
/// rules.
public sealed record RestoreTabSet(Guid WorkspaceId, Guid WindowId, Guid SpaceId, IReadOnlyList<Guid> ArchivedTabIds,
    IReadOnlyList<string> Addresses, IReadOnlyList<Guid> OpenTabIds, IReadOnlyList<Guid> PreviousOrder)
    : SessionIntent(WorkspaceId) {
    #region Variables

    /// Collections are owned when constructed or replaced on a copy.
    public IReadOnlyList<Guid> ArchivedTabIds {
        get;
        init => field = [.. value];
    } = [.. ArchivedTabIds];

    public IReadOnlyList<string> Addresses {
        get;
        init => field = [.. value];
    } = [.. Addresses];

    public IReadOnlyList<Guid> OpenTabIds {
        get;
        init => field = [.. value];
    } = [.. OpenTabIds];

    /// The open tab order before an archive, only supplied by its Undo action.
    public IReadOnlyList<Guid> PreviousOrder {
        get;
        init => field = [.. value];
    } = [.. PreviousOrder];

    #endregion

    #region Actions - Session

    internal override SessionEdit? Edit(NativeSessionAuthority workspace, SessionTurn turn) {
        var space = workspace.Editable(turn.Basis, SpaceId);
        var (toRestore, restoredIds) = CollectArchived(space, turn.Basis);
        var toOpen = CollectAddresses(space, turn.Basis, toRestore, restoredIds);
        if (toRestore.Count == 0 && toOpen.Count == 0) return null;
        var remaining = toRestore.Count == 0
            ? space
            : space with { ArchivedTabs = [.. space.ArchivedTabs.Where(archived => !restoredIds.Contains(archived.Tab.Id))] };
        var edited = BrowserTabCollection.Restore(remaining);
        var focusTab = ApplyRestoresAndOpens(workspace, edited, toRestore, toOpen, turn.Now);
        if (PreviousOrder.Count > 0 && toOpen.Count == 0)
            edited.RestoreOrder(PreviousOrder, restoredIds);
        var followUp = new WindowFollowUp(workspace.IssuingWindow(WindowId));
        var currentShown = followUp.Window?.Tab(space.Id) is { } shownId
            ? edited.Tabs.FirstOrDefault(tab => tab.Id == shownId) : null;
        bool preservesSelection = currentShown is not null && !currentShown.Content.IsStartPage;
        if (preservesSelection)
            followUp.ShowSpace(space.Id);
        else if (focusTab is { } shown)
            followUp.ShowTab(space.Id, shown).ShowSpace(space.Id);
        return new(turn.Basis.Replacing(edited.Capture(remaining)), SyncStaging.Batch, followUp);
    }

    private (List<ArchivedTabState> Entries, HashSet<Guid> Ids) CollectArchived(SpaceState space, SessionState basis) {
        var archivedLookup = space.ArchivedTabs.ToDictionary(archived => archived.Tab.Id);
        List<ArchivedTabState> entries = [];
        var ids = new HashSet<Guid>();
        foreach (var id in ArchivedTabIds) {
            if (!ids.Add(id) || !archivedLookup.TryGetValue(id, out var archived)) continue;
            RequireUnusedTabId(basis, id);
            entries.Add(archived);
        }
        return (entries, ids);
    }

    private List<(Guid TabId, string Address)> CollectAddresses(SpaceState space, SessionState basis,
        IReadOnlyList<ArchivedTabState> toRestore, HashSet<Guid> restoredIds) {
        var openPlaces = space.Tabs.Select(tab => PlaceText.Of(tab).Place).OfType<string>().ToHashSet(StringComparer.Ordinal);
        foreach (var archived in toRestore)
            if (PlaceText.Of(archived.Tab).Place is { } place) openPlaces.Add(place);
        List<(Guid TabId, string Address)> results = [];
        var usedIds = new HashSet<Guid>(restoredIds);
        int count = Math.Min(Addresses.Count, OpenTabIds.Count);
        for (int index = 0; index < count; index++) {
            Guid tabId = OpenTabIds[index];
            string address = Addresses[index];
            if (!usedIds.Add(tabId)) continue;
            RequireUnusedTabId(basis, tabId);
            if (PaletteMemory.Place(address) is { } place && !openPlaces.Add(place)) continue;
            results.Add((tabId, address));
        }
        return results;
    }

    private static Guid? ApplyRestoresAndOpens(NativeSessionAuthority workspace, BrowserTabCollection edited,
        IReadOnlyList<ArchivedTabState> toRestore, IReadOnlyList<(Guid TabId, string Address)> toOpen, DateTimeOffset now) {
        Guid? focusTab = null;
        // Restore parent tabs before child tabs so nested parent-child grouping
        // survives when both were archived together.
        var batchIds = toRestore.Select(entry => entry.Tab.Id).ToHashSet();
        var parentsFirst = toRestore
            .OrderBy(entry => entry.Tab.ParentTabId is { } parent && batchIds.Contains(parent) ? 1 : 0)
            .ToList();
        foreach (var archived in parentsFirst) {
            var restored = edited.RestoreArchived(archived.Tab, now, preserveGrouping: true);
            focusTab ??= restored.Id;
        }
        foreach (var (tabId, address) in toOpen) {
            var created = BrowserTab.Restore(workspace.NewTab(tabId, new TabContent(address, View: null, Title: null),
                TabPlacement.Current, now));
            edited.InsertTab(created, null);
            focusTab ??= created.Id;
        }
        return focusTab;
    }

    private static void RequireUnusedTabId(SessionState basis, Guid tabId) {
        if (basis.Spaces.Any(candidate => candidate.Tabs.Any(tab => tab.Id == tabId)))
            throw new Rejected(new TabAlreadyExists(tabId));
    }

    #endregion

    #region Actions - Equality

    public bool Equals(RestoreTabSet? other) => ReferenceEquals(this, other) || other is not null
        && WorkspaceId == other.WorkspaceId
        && WindowId == other.WindowId
        && SpaceId == other.SpaceId
        && ArchivedTabIds.SequenceEqual(other.ArchivedTabIds)
        && Addresses.SequenceEqual(other.Addresses)
        && OpenTabIds.SequenceEqual(other.OpenTabIds)
        && PreviousOrder.SequenceEqual(other.PreviousOrder);

    public override int GetHashCode() =>
        HashCode.Combine(WorkspaceId, WindowId, SpaceId, ArchivedTabIds.Count, Addresses.Count, OpenTabIds.Count, PreviousOrder.Count);

    #endregion
}
