using System.Security.Cryptography;

using OdeCore.Contracts;
using OdeCore.Domain;

namespace OdeCore.Application;

/// Compares and merges a dated automatic export folder against the local
/// workspace without disturbing open tabs (`TabPlacement.Current`), local-only
/// Spaces or items, credentials, cookies, passkeys, or unapproved Boost scripts.
internal static class ExportFolderMerge {
    #region Types

    internal sealed record PlanResult(ExportFolderDiff Diff, SessionState? MergedSession);

    private sealed record CandidateExport(string Path, string Name, DateTimeOffset ExportedAt,
        IReadOnlyList<BrowserDataSpace> Spaces, string Digest, int UnapprovedScripts);

    private sealed class MergeCounts {
        public int SpacesAdded { get; set; }
        public int FoldersAdded { get; set; }
        public int FoldersUpdated { get; set; }
        public int TabsAdded { get; set; }
        public int TabsUpdated { get; set; }
        public int BoostsAdded { get; set; }
        public int BoostsUpdated { get; set; }
        public int ConflictsResolved { get; set; }

        public bool HasChanges => SpacesAdded > 0 || FoldersAdded > 0 || FoldersUpdated > 0
            || TabsAdded > 0 || TabsUpdated > 0 || BoostsAdded > 0 || BoostsUpdated > 0;
    }

    #endregion

    #region Actions - Inspection

    /// Reads the newest valid export in `folder` by UTC `ExportedAt` and
    /// computes the diff against `local` without mutating state.
    public static ExportFolderDiff Inspect(SessionState local, string folder, string? lastAppliedExportName,
        DateTimeOffset? localBaselineAt) {
        ArgumentNullException.ThrowIfNull(local);
        var candidate = ReadNewestExport(folder);
        if (candidate is null) return EmptyDiff();
        if (candidate.Name == lastAppliedExportName) {
            return new(candidate.Path, candidate.Name, candidate.ExportedAt, candidate.Digest, HasChanges: false,
                0, 0, 0, 0, 0, 0, 0, 0);
        }
        return Apply(local, candidate.Spaces, candidate.ExportedAt, localBaselineAt, candidate.ExportedAt,
            new SystemIdSource(), candidate.Path, candidate.Name, candidate.Digest, candidate.UnapprovedScripts).Diff;
    }

    private static ExportFolderDiff EmptyDiff() => new(null, null, null, null, HasChanges: false, 0, 0, 0, 0, 0, 0, 0, 0);

    private static CandidateExport? ReadNewestExport(string folder) {
        if (string.IsNullOrWhiteSpace(folder)) return null;
        var candidates = ExportFolder.ListReadable(folder);
        if (candidates.Count == 0) return null;
        CandidateExport? best = null;
        Exception? firstFailure = null;
        foreach (string exportPath in candidates) {
            try {
                var contents = ImportFile.Read(ExportFolder.ResolveBrowserDataPath(exportPath),
                    BrowserDataFile.MaximumBytes, new ArchiveTooLarge(), new FileUnreadable());
                var (exportedAt, spaces, unapprovedScripts) = BrowserDataFile.ReadWithMetadata(contents);
                string digest = Convert.ToHexString(SHA256.HashData(contents));
                var entry = new CandidateExport(exportPath, Path.GetFileName(exportPath), exportedAt, spaces, digest, unapprovedScripts);
                if (best is null || entry.ExportedAt > best.ExportedAt
                    || (entry.ExportedAt == best.ExportedAt && string.CompareOrdinal(entry.Name, best.Name) > 0)) {
                    best = entry;
                }
            } catch (Exception error) when (error is Rejected or IOException or UnauthorizedAccessException) {
                firstFailure ??= error;
            }
        }
        if (best is null && firstFailure is not null) throw firstFailure;
        return best;
    }

    #endregion

    #region Actions - Merging

    /// Plans or applies a merge of `incoming` (exported at `exportedAt`) into `local`.
    public static PlanResult Apply(SessionState local, IReadOnlyList<BrowserDataSpace> incoming, DateTimeOffset exportedAt,
        DateTimeOffset? localBaselineAt, DateTimeOffset now, IIdSource ids, string exportPath, string exportName,
        string contentDigest, int unapprovedScriptsSkipped) {
        ArgumentNullException.ThrowIfNull(local);
        ArgumentNullException.ThrowIfNull(incoming);
        ArgumentNullException.ThrowIfNull(ids);

        var counts = new MergeCounts();
        var mergedSpaces = local.Spaces.ToList();
        var matchedIndices = new HashSet<int>();
        var reservedFolderIds = local.Spaces.SelectMany(space => space.Folders).Select(folder => folder.Id).ToHashSet();
        var incomingIsNewer = localBaselineAt is null || exportedAt > localBaselineAt;

        foreach (var incomingSpace in incoming) {
            int matchIndex = FindMatchingSpaceIndex(mergedSpaces, local, matchedIndices, incomingSpace.Name);
            if (matchIndex >= 0) {
                matchedIndices.Add(matchIndex);
                mergedSpaces[matchIndex] = MergeSpace(mergedSpaces[matchIndex], incomingSpace, exportedAt,
                    incomingIsNewer, reservedFolderIds, ids, counts);
            } else if (mergedSpaces.Count < SessionState.MaximumSpaces) {
                var materialized = MaterializeAddedSpace(incomingSpace, reservedFolderIds, ids, now);
                mergedSpaces.Add(materialized);
                counts.SpacesAdded++;
            }
        }

        SessionState? nextSession = null;
        if (counts.HasChanges) {
            var candidate = local with { Spaces = mergedSpaces };
            nextSession = NativeSessionMaintenance.Repair(candidate, now, emptySpace: null, ids, out _);
        }

        var diff = new ExportFolderDiff(exportPath, exportName, exportedAt, contentDigest, counts.HasChanges,
            counts.SpacesAdded, counts.FoldersAdded, counts.TabsAdded, counts.TabsUpdated,
            counts.BoostsAdded, counts.BoostsUpdated, counts.ConflictsResolved, unapprovedScriptsSkipped);
        return new(diff, nextSession);
    }

    private static SpaceState MaterializeAddedSpace(BrowserDataSpace incoming, HashSet<Guid> reservedFolderIds,
        IIdSource ids, DateTimeOffset now) {
        var added = incoming.Materialize(ids, now);
        var folderMap = new Dictionary<Guid, Guid>();
        var folders = new List<FolderState>(added.Folders.Count);
        foreach (var folder in added.Folders) {
            var id = folder.Id;
            while (!reservedFolderIds.Add(id)) id = ids.Next();
            folderMap[folder.Id] = id;
            folders.Add(folder with { Id = id });
        }
        var remappedFolders = folders.Select(f => f with {
            ParentId = f.ParentId is { } parent && folderMap.TryGetValue(parent, out var mapped) ? mapped : null
        }).ToArray();
        var remappedTabs = added.Tabs.Select(t => t.FolderId is { } fid && folderMap.TryGetValue(fid, out var mapped)
            ? t with { FolderId = mapped } : t).ToArray();
        return added with { Folders = remappedFolders, Tabs = remappedTabs };
    }

    private static int FindMatchingSpaceIndex(IReadOnlyList<SpaceState> spaces, SessionState local,
        HashSet<int> alreadyMatched, string incomingName) {
        int exact = FindSpaceIndex(spaces, local, alreadyMatched, incomingName, StringComparison.Ordinal, trim: false);
        if (exact >= 0) return exact;
        return FindSpaceIndex(spaces, local, alreadyMatched, incomingName.Trim(), StringComparison.OrdinalIgnoreCase, trim: true);
    }

    private static int FindSpaceIndex(IReadOnlyList<SpaceState> spaces, SessionState local, HashSet<int> alreadyMatched,
        string target, StringComparison comparison, bool trim) {
        for (int index = 0; index < spaces.Count; index++) {
            if (alreadyMatched.Contains(index) || local.PendingDeletion(spaces[index].Id) is not null) continue;
            string name = trim ? spaces[index].Settings.Name.Trim() : spaces[index].Settings.Name;
            if (string.Equals(name, target, comparison)) return index;
        }
        return -1;
    }

    private static SpaceState MergeSpace(SpaceState local, BrowserDataSpace incoming, DateTimeOffset exportedAt,
        bool incomingIsNewer, HashSet<Guid> reservedFolderIds, IIdSource ids, MergeCounts counts) {
        var (mergedFolders, folderMap) = MergeFolders(local.Folders, incoming.Folders, incomingIsNewer,
            reservedFolderIds, ids, counts);
        var mergedTabs = MergeTabs(local.Tabs, incoming.Tabs, folderMap, incomingIsNewer, ids, counts);
        var mergedBoosts = MergeBoosts(local.Settings.Boosts, incoming.Boosts, incomingIsNewer, counts);
        if (mergedBoosts == local.Settings.Boosts && mergedFolders.SequenceEqual(local.Folders)
            && mergedTabs.SequenceEqual(local.Tabs)) {
            return local;
        }
        return local with {
            Folders = mergedFolders,
            Tabs = mergedTabs,
            Settings = local.Settings with { Boosts = mergedBoosts }
        };
    }

    #endregion

    #region Actions - Folders

    private static (IReadOnlyList<FolderState> Folders, Dictionary<Guid, Guid> IdMap) MergeFolders(
        IReadOnlyList<FolderState> localFolders, IReadOnlyList<BrowserDataFolder> incomingFolders,
        bool incomingIsNewer, HashSet<Guid> reservedFolderIds, IIdSource ids, MergeCounts counts) {
        var merged = localFolders.ToList();
        var idMap = new Dictionary<Guid, Guid>();
        var matchedLocal = new HashSet<Guid>();

        foreach (var incoming in OrderedIncomingFolders(incomingFolders)) {
            if (incoming.Location == TabPlacement.Current) continue;
            if (!ImportText.IsKept(incoming.Title, ImportText.MaximumFolderTitle)
                || !ImportText.IsKept(incoming.Symbol, ImportText.MaximumSymbol)) {
                throw BrowserDataValue.Invalid();
            }
            Guid? mappedParent = incoming.ParentId is { } parent && idMap.TryGetValue(parent, out var mapped) ? mapped : null;
            int localIndex = FindMatchingFolderIndex(merged, matchedLocal, incoming, mappedParent);
            if (localIndex >= 0) {
                var existing = merged[localIndex];
                matchedLocal.Add(existing.Id);
                idMap[incoming.Id] = existing.Id;
                if (incomingIsNewer && FolderLookDiffers(existing, incoming)) {
                    merged[localIndex] = existing with {
                        Title = incoming.Title,
                        Symbol = incoming.Symbol,
                        Color = incoming.Color
                    };
                    counts.FoldersUpdated++;
                    counts.ConflictsResolved++;
                }
            } else if (merged.Count < FolderTree.MaximumCount) {
                var nextId = ids.Next();
                while (!reservedFolderIds.Add(nextId)) nextId = ids.Next();
                idMap[incoming.Id] = nextId;
                merged.Add(incoming.Materialize(nextId, mappedParent));
                counts.FoldersAdded++;
            }
        }
        return (merged, idMap);
    }

    private static bool FolderLookDiffers(FolderState local, BrowserDataFolder incoming) =>
        local.Title != incoming.Title || local.DisplaySymbol != incoming.Symbol || !local.DisplayColor.Equals(incoming.Color);

    private static List<BrowserDataFolder> OrderedIncomingFolders(IReadOnlyList<BrowserDataFolder> incoming) {
        var durable = incoming.Where(f => f.Location != TabPlacement.Current).ToList();
        var ordered = new List<BrowserDataFolder>(durable.Count);
        var emitted = new HashSet<Guid>();
        bool added = true;
        while (ordered.Count < durable.Count && added) {
            added = false;
            foreach (var folder in durable) {
                if (emitted.Contains(folder.Id)) continue;
                if (folder.ParentId is { } parent && durable.Any(f => f.Id == parent) && !emitted.Contains(parent)) continue;
                ordered.Add(folder);
                emitted.Add(folder.Id);
                added = true;
            }
        }
        foreach (var remaining in durable.Where(f => !emitted.Contains(f.Id))) ordered.Add(remaining);
        return ordered;
    }

    private static int FindMatchingFolderIndex(IReadOnlyList<FolderState> merged, HashSet<Guid> matchedLocal,
        BrowserDataFolder incoming, Guid? mappedParent) {
        for (int i = 0; i < merged.Count; i++) {
            var f = merged[i];
            if (!matchedLocal.Contains(f.Id) && f.Location == incoming.Location && f.Id == incoming.Id) return i;
        }
        string targetTitle = incoming.Title.Trim();
        for (int i = 0; i < merged.Count; i++) {
            var f = merged[i];
            if (!matchedLocal.Contains(f.Id) && f.Location == incoming.Location && f.ParentId == mappedParent
                && string.Equals(f.Title.Trim(), targetTitle, StringComparison.OrdinalIgnoreCase)) {
                return i;
            }
        }
        return -1;
    }

    #endregion

    #region Actions - Tabs

    private static IReadOnlyList<TabState> MergeTabs(IReadOnlyList<TabState> localTabs,
        IReadOnlyList<BrowserDataTab> incomingTabs, Dictionary<Guid, Guid> folderMap, bool incomingIsNewer,
        IIdSource ids, MergeCounts counts) {
        var merged = localTabs.ToList();
        var matchedLocal = new HashSet<Guid>();
        int pinnedCount = merged.Count(tab => tab.Placement == TabPlacement.Pinned);
        var emptySplits = new Dictionary<Guid, Guid>();

        foreach (var incoming in incomingTabs) {
            if (!incoming.Placement.IsDurable) continue;
            var resolvedFolderId = incoming.Placement.HoldsFolders && incoming.FolderId is { } fid
                && folderMap.TryGetValue(fid, out var mapped) ? mapped : (Guid?)null;
            int localIndex = FindMatchingDurableTabIndex(merged, matchedLocal, incoming, resolvedFolderId);
            if (localIndex >= 0) {
                var existing = merged[localIndex];
                matchedLocal.Add(existing.Id);
                merged[localIndex] = MergeMatchedTab(existing, incoming, resolvedFolderId, incomingIsNewer, ref pinnedCount, counts);
            } else if (merged.Count < BrowserDataSpace.MaximumTabs) {
                var placement = incoming.Placement == TabPlacement.Pinned && pinnedCount >= TabPlacement.PinnedCapacity
                    ? TabPlacement.Saved : incoming.Placement;
                if (placement == TabPlacement.Pinned) pinnedCount++;
                var targetFolder = placement.HoldsFolders && resolvedFolderId is not null ? incoming.FolderId : null;
                var normalizedInput = incoming with {
                    Placement = placement,
                    FolderId = targetFolder,
                    SplitGroupId = null,
                    ParentTabId = null,
                    CollapsesNestedTabs = false
                };
                merged.Add(normalizedInput.Materialize(ids.Next(), folderMap, emptySplits));
                counts.TabsAdded++;
            }
        }
        return merged;
    }

    private static TabState MergeMatchedTab(TabState existing, BrowserDataTab incoming, Guid? resolvedFolderId,
        bool incomingIsNewer, ref int pinnedCount, MergeCounts counts) {
        // Validate incoming tab fields even if local wins on timestamp.
        ValidateTabAddresses(incoming);
        if (!ShouldOverwriteTab(existing, incoming, incomingIsNewer)) return existing;

        var targetPlacement = ResolveMatchedPlacement(existing, incoming, pinnedCount);
        var targetFolder = targetPlacement.HoldsFolders ? resolvedFolderId : null;
        var (targetUrl, targetSavedUrl) = ResolveMatchedUrls(existing, incoming);
        if (HasSameDurableFields(existing, incoming, targetUrl, targetSavedUrl, targetPlacement, targetFolder)) {
            return existing;
        }
        AdjustPinnedCount(existing.Placement, targetPlacement, ref pinnedCount);
        counts.TabsUpdated++;
        counts.ConflictsResolved++;
        return existing with {
            Title = incoming.Title,
            Url = targetUrl,
            SavedUrl = targetSavedUrl,
            Symbol = incoming.Symbol,
            Placement = targetPlacement,
            FolderId = targetFolder,
            LastActivatedAt = incoming.LastActivatedAt
        };
    }

    private static bool ShouldOverwriteTab(TabState existing, BrowserDataTab incoming, bool incomingIsNewer) {
        if (incoming.LastActivatedAt > existing.LastActivatedAt) return true;
        return incoming.LastActivatedAt == existing.LastActivatedAt && incomingIsNewer;
    }

    private static TabPlacement ResolveMatchedPlacement(TabState existing, BrowserDataTab incoming, int pinnedCount) {
        bool exceedsPinnedCapacity = incoming.Placement == TabPlacement.Pinned
            && existing.Placement != TabPlacement.Pinned
            && pinnedCount >= TabPlacement.PinnedCapacity;
        return exceedsPinnedCapacity ? existing.Placement : incoming.Placement;
    }

    private static (string? Url, string? SavedUrl) ResolveMatchedUrls(TabState existing, BrowserDataTab incoming) {
        if (incoming.NativeContent is not null) return (null, null);
        string? url = incoming.Url ?? existing.Url;
        return (url, incoming.SavedUrl ?? url);
    }

    private static bool HasSameDurableFields(TabState existing, BrowserDataTab incoming, string? url,
        string? savedUrl, TabPlacement placement, Guid? folderId) =>
        existing.Title == incoming.Title && existing.Url == url && existing.SavedUrl == savedUrl
        && existing.Symbol == incoming.Symbol && existing.Placement == placement && existing.FolderId == folderId;

    private static void AdjustPinnedCount(TabPlacement previousPlacement, TabPlacement nextPlacement, ref int pinnedCount) {
        if (nextPlacement == TabPlacement.Pinned && previousPlacement != TabPlacement.Pinned) pinnedCount++;
        else if (nextPlacement != TabPlacement.Pinned && previousPlacement == TabPlacement.Pinned) pinnedCount--;
    }

    private static void ValidateTabAddresses(BrowserDataTab incoming) {
        if (!ImportText.IsKept(incoming.Title, ImportText.MaximumTitle)
            || !ImportText.IsKept(incoming.Symbol, ImportText.MaximumSymbol)
            || !ImportAddress.TryReadStored(incoming.Url, removesFragment: false, out _)
            || !ImportAddress.TryReadStored(incoming.SavedUrl, removesFragment: false, out _)) {
            throw BrowserDataValue.Invalid();
        }
    }

    private static int FindMatchingDurableTabIndex(IReadOnlyList<TabState> merged, HashSet<Guid> matchedLocal,
        BrowserDataTab incoming, Guid? resolvedFolderId) {
        int byId = FindDurableTabIndex(merged, matchedLocal, tab => tab.Placement.IsDurable && tab.Id == incoming.Id);
        if (byId >= 0) return byId;
        if (DurableKey(incoming) is not { } incomingKey) return -1;
        int exactPlacement = FindDurableTabIndex(merged, matchedLocal, tab =>
            tab.Placement == incoming.Placement && tab.FolderId == resolvedFolderId && DurableKey(tab) == incomingKey);
        if (exactPlacement >= 0) return exactPlacement;
        return FindDurableTabIndex(merged, matchedLocal,
            tab => tab.Placement.IsDurable && DurableKey(tab) == incomingKey);
    }

    private static int FindDurableTabIndex(IReadOnlyList<TabState> merged, HashSet<Guid> matchedLocal,
        Func<TabState, bool> matches) {
        for (int i = 0; i < merged.Count; i++) {
            var tab = merged[i];
            if (!matchedLocal.Contains(tab.Id) && matches(tab)) return i;
        }
        return -1;
    }

    private static string? DurableKey(TabState tab) =>
        tab.NativeContent is { } native ? "native:" + native.Kind : tab.SavedAddress is { } addr ? "url:" + addr : null;

    private static string? DurableKey(BrowserDataTab tab) =>
        tab.NativeContent is { } native ? "native:" + native.Kind
            : (tab.SavedUrl ?? tab.Url) is { } addr ? "url:" + addr : null;

    #endregion

    #region Actions - Boosts

    private static SpaceBoosts? MergeBoosts(SpaceBoosts? localBoosts, SpaceBoosts? incomingBoosts,
        bool incomingIsNewer, MergeCounts counts) {
        if (incomingBoosts is not { Sites.Count: > 0 }) return localBoosts;
        var current = localBoosts;
        foreach (var incoming in incomingBoosts.Sites) {
            var sanitized = incoming.CustomJs.Length == 0 ? incoming : incoming with { CustomJs = "" };
            var existing = current?.For(sanitized.Site);
            if (existing is null) {
                if ((current?.Sites.Count ?? 0) >= SpaceBoosts.MaximumBoosts) continue;
                current = (current ?? new([])).Setting(sanitized);
                counts.BoostsAdded++;
            } else if (incomingIsNewer) {
                var merged = existing.CustomJs.Length == 0 ? sanitized : sanitized with { CustomJs = existing.CustomJs };
                if (!existing.Equals(merged)) {
                    current = current!.Setting(merged);
                    counts.BoostsUpdated++;
                    counts.ConflictsResolved++;
                }
            }
        }
        return current;
    }

    #endregion
}
