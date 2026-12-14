using OdeCore.Application;
using OdeCore.Domain;

namespace OdeCore.Contracts;

/// Applies a Split View arrangement to the active split in `WindowId`, optionally
/// growing a lone tab or smaller split up to `TargetCount` (2..4) with eligible
/// adjacent tabs in the same sidebar list.
public sealed record ArrangeWindowSplit(
    Guid WorkspaceId,
    Guid WindowId,
    Guid SpaceId,
    SplitArrangement Arrangement,
    int? TargetCount = null) : SessionIntent(WorkspaceId) {
    #region Actions - Session

    internal override SessionEdit? Edit(NativeSessionAuthority workspace, SessionTurn turn) {
        var space = workspace.Editable(turn.Basis, SpaceId);
        var window = workspace.IssuingWindow(WindowId);
        if (window?.Tab(SpaceId) is not { } shownTabId) throw new Rejected(new UnknownTab(Guid.Empty));

        var edited = BrowserTabCollection.Restore(space);
        var shown = edited.Tab(shownTabId);
        if (shown.Content.IsStartPage) throw new Rejected(new WebPagesOnly(shownTabId));

        Guid activeTabId = shownTabId;
        var copies = new List<(Guid Source, Guid Copy)>();
        var groupCopies = new List<(Guid Source, Guid Copy)>();
        if (TargetCount is { } requested) {
            JoinAdditionalTabs(edited, requested, turn.Ids, turn.Now, ref activeTabId, copies, groupCopies);
        }

        var finalMembers = edited.SplitMembers(activeTabId);
        if (finalMembers.Count < SplitGroupState.MinimumShownMembers)
            throw new Rejected(new SplitNeedsTwoTabs(BrowserTabCollection.MaximumSplitMembers));

        foreach (var (source, copyId) in copies) workspace.StartFromSourcePage(edited.Tab(copyId), source, WindowId, turn.Pages);
        foreach (var (source, copy) in groupCopies) edited.CopySplitMetadata(source, copy, turn.Now);
        edited.SetSplitArrangement(finalMembers[0].SplitGroupId!.Value, Arrangement, turn.Now);
        edited.PruneSplitMetadata();

        var followUp = new WindowFollowUp(window).ShowTab(space.Id, activeTabId).ShowSpace(space.Id);
        var events = copies.Count > 0 ? new SessionTabEvents([.. copies.Select(p => new SessionTabCopy(p.Source, p.Copy))], null) : null;
        return new(turn.Basis.Replacing(edited.Capture(space)), SyncStaging.Edit, followUp, events);
    }

    private static void JoinAdditionalTabs(BrowserTabCollection edited, int requested, IIdSource ids, DateTimeOffset now,
        ref Guid activeTabId, List<(Guid Source, Guid Copy)> copies, List<(Guid Source, Guid Copy)> groupCopies) {
        int target = Math.Clamp(requested, SplitGroupState.MinimumShownMembers, BrowserTabCollection.MaximumSplitMembers);
        var candidates = GatherCandidates(edited, activeTabId);
        foreach (var candidateId in candidates) {
            if (edited.SplitMembers(activeTabId).Count >= target) break;
            Guid currentActive = activeTabId;
            var oldGroup = edited.Tab(currentActive).SplitGroupId;
            var joined = edited.JoinSplit(candidateId, currentActive, null, ids, now);
            copies.AddRange(joined.Copies);
            var targetCopy = joined.Copies.FirstOrDefault(pair => pair.Source == currentActive);
            if (targetCopy == default) continue;
            activeTabId = targetCopy.Copy;
            if (oldGroup is { } copiedFrom && edited.Tab(activeTabId).SplitGroupId is { } copiedTo)
                groupCopies.Add((copiedFrom, copiedTo));
        }
    }

    private static List<Guid> GatherCandidates(BrowserTabCollection edited, Guid anchorTabId) {
        var initial = edited.SplitMembers(anchorTabId);
        var memberIds = initial.Select(tab => tab.Id).ToHashSet();
        var anchor = initial[^1];
        var tabs = edited.Tabs;
        int firstIndex = -1, lastIndex = -1;
        for (int i = 0; i < tabs.Count; i++) {
            if (tabs[i].Id == initial[0].Id) firstIndex = i;
            if (tabs[i].Id == anchor.Id) lastIndex = i;
        }
        bool Eligible(BrowserTab tab) =>
            tab.Placement == anchor.Placement && tab.FolderId == anchor.FolderId
            && tab.SplitGroupId is null && !tab.Content.IsStartPage && !memberIds.Contains(tab.Id);

        var result = new List<Guid>();
        for (int i = lastIndex + 1; i < tabs.Count; i++) {
            if (Eligible(tabs[i])) result.Add(tabs[i].Id);
        }
        for (int i = firstIndex - 1; i >= 0; i--) {
            if (Eligible(tabs[i])) result.Add(tabs[i].Id);
        }
        return result;
    }

    #endregion
}
