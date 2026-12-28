using OdeCore.Contracts;

namespace OdeCore.Domain;

public sealed partial class BrowserTabCollection {
    #region Actions - Lifetime

    /// Archives a Quick Window's page as the closed open tab `closed`.
    /// Refused with `TabAlreadyExists` when the Space holds its identity.
    public void ArchiveTransient(TabState closed, DateTimeOffset now) {
        if (tabs.Any(t => t.Id == closed.Id) || archive.Any(archived => archived.Tab.Id == closed.Id))
            throw new Rejected(new TabAlreadyExists(closed.Id));
        archive.Add(new(closed, now, ArchiveReason.QuickWindow));
    }

    public BrowserTab RestoreArchived(TabState source, DateTimeOffset now) =>
        RestoreArchived(source, now, preserveGrouping: false);

    /// Restores an archived tab into `TabPlacement.Current`. When
    /// `preserveGrouping` is true, keeps its `FolderId` if that current-tab
    /// folder still exists in the Space and keeps its `ParentTabId` if that
    /// parent tab is open in the Space.
    public BrowserTab RestoreArchived(TabState source, DateTimeOffset now, bool preserveGrouping) {
        Guid? folderId = preserveGrouping && TabPlacement.Current.HoldsFolders
            && source.FolderId is { } folder
            && folders.Any(existing => existing.Id == folder && existing.Location == TabPlacement.Current)
            ? folder : null;
        Guid? parentTabId = preserveGrouping && source.ParentTabId is { } parent
            && tabs.Any(existing => existing.Id == parent && !existing.Placement.IsDurable)
            ? parent : null;
        var tab = BrowserTab.Restore(source with {
            Placement = TabPlacement.Current,
            FolderId = folderId,
            ParentTabId = parentTabId,
            SplitGroupId = null,
            LastActivatedAt = now,
            PositionModifiedAt = BrowserEditTimestamp.Normalize(now)
        });
        int? insertIndex = folderId is { } groupFolder ? InsertionIndexForFolder(groupFolder) : null;
        InsertTab(tab, insertIndex);
        return tab;
    }

    /// Reinsert an undone batch only when the surviving tabs are still in the
    /// same order. Never undo an intervening reorder or cross placement boundaries.
    public void RestoreOrder(IReadOnlyList<Guid> previous, HashSet<Guid> restored) {
        if (previous.Count != tabs.Count || previous.Distinct().Count() != previous.Count) return;
        var byId = tabs.ToDictionary(tab => tab.Id);
        if (!previous.All(byId.ContainsKey)) return;
        if (!previous.Where(id => !restored.Contains(id)).SequenceEqual(
            tabs.Where(tab => !restored.Contains(tab.Id)).Select(tab => tab.Id))) return;
        if (!previous.Select(id => byId[id].Placement).SequenceEqual(tabs.Select(tab => tab.Placement))) return;
        tabs.Clear();
        tabs.AddRange(previous.Select(id => byId[id]));
    }

    private int? InsertionIndexForFolder(Guid folderId) {
        int last = tabs.FindLastIndex(t => t.Placement == TabPlacement.Current && t.FolderId == folderId);
        return last >= 0 ? last + 1 : null;
    }

    /// Puts a saved or pinned tab's page away, returning the tab to its saved
    /// address when `returnToSavedUrl`, and answers the tab its window shows
    /// next: `fallback` in place of the tab when it showed it.
    public Guid? CloseDurable(Guid id, Guid? selected, Guid? fallback, bool returnToSavedUrl) {
        var tab = Tab(id);
        if (returnToSavedUrl) tab.ReturnToSavedUrl();
        return selected == id ? fallback is { } other && other != id && tabs.Any(t => t.Id == other)
            ? other : null : selected;
    }

    /// Archives open tabs unused for longer than `lifetime`. The tab the caller
    /// shows and any tab in `kept` (tabs other windows show) survive.
    public Guid? CleanupCurrentTabs(Guid? selected, TimeSpan lifetime, DateTimeOffset now,
        IReadOnlyCollection<Guid>? kept = null) {
        var expired = tabs.Where(t => !t.Placement.IsDurable && !t.Content.IsStartPage
            && t.Id != selected && kept?.Contains(t.Id) != true && now - t.LastActivatedAt > lifetime).ToArray();
        var ids = expired.Select(t => t.Id).ToHashSet();
        var nextFolders = new FolderTree(folders).PreserveOrder(ids, tabs);
        foreach (var tab in expired)
            archive.Add(new(tab.State with { SplitGroupId = null }, now, ArchiveReason.AutoCleanup));
        tabs.RemoveAll(t => ids.Contains(t.Id));
        folders.Clear(); folders.AddRange(nextFolders);
        // Maintenance preserves an empty selection and does not dissolve a
        // surviving split. User-driven dismissal has a different contract.
        if (selected is not null && !tabs.Any(t => t.Id == selected))
            selected = FallbackSelection();
        return selected;
    }

    #endregion
}
