using OdeCore.Contracts;

namespace OdeCore.Domain;

public sealed partial class BrowserTabCollection {
    #region Actions - Split metadata

    /// A split copied into new tabs keeps its name, icon, tint and arrangement,
    /// each recorded as chosen now so the copy's fields win over nothing older.
    public void CopySplitMetadata(Guid source, Guid copy, DateTimeOffset now) {
        if (splitGroups.FirstOrDefault(group => group.Id == source) is not { } metadata) return;
        var changedAt = BrowserEditTimestamp.Normalize(now);
        splitGroups.Add(metadata with {
            Id = copy,
            TitleModifiedAt = changedAt,
            IconModifiedAt = changedAt,
            TintModifiedAt = changedAt,
            ArrangementModifiedAt = changedAt
        });
    }

    /// Records the split's pane arrangement, updating its edit timestamp.
    public void SetSplitArrangement(Guid groupId, SplitArrangement arrangement, DateTimeOffset now) {
        var changedAt = BrowserEditTimestamp.Normalize(now);
        int index = splitGroups.FindIndex(group => group.Id == groupId);
        if (index < 0) {
            splitGroups.Add(new SplitGroupState(groupId, Arrangement: arrangement, ArrangementModifiedAt: changedAt));
            return;
        }
        var current = splitGroups[index];
        if (current.Arrangement == arrangement) return;
        splitGroups[index] = current with { Arrangement = arrangement, ArrangementModifiedAt = changedAt };
    }

    /// Drops what was chosen for splits no tab belongs to any longer.
    public void PruneSplitMetadata() {
        var retained = tabs.Where(tab => tab.SplitGroupId is not null).Select(tab => tab.SplitGroupId!.Value).ToHashSet();
        splitGroups.RemoveAll(group => !retained.Contains(group.Id));
    }

    #endregion
}
