using OdeCore.Contracts;

using Xunit;

namespace OdeCore.Tests;

/// Removing a Space loses none of its tabs: its pinned, saved and open tabs
/// go to the Archive of the Space that takes its place, as closed tabs, and
/// Reopen Closed Tab brings them back there.
public sealed partial class BrowserContractsTests {
    [Fact]
    public void RemovingASpacePutsItsPinnedSavedAndOpenTabsInTheNextSpacesArchive() {
        using var device = new TestDevice(MaximalDocument());
        var core = device.Authority;
        TestGrants.UnlockGuarded(device.Send, device.Workspace, core.Current);
        var removed = core.Current.Spaces.Where(space =>
                !core.Current.Leads(space.Id) && core.Current.PendingDeletion(space.Id) is null
                && space.Tabs.Any(tab => !tab.IsStartPage))
            .MaxBy(space => space.Tabs.Select(tab => tab.Placement).Distinct().Count())!;
        Assert.True(removed.Tabs.Select(tab => tab.Placement).Distinct().Count() > 1, "a Space with tabs of more than one kind");
        var window = device.Open(removed.Id);
        var kept = removed.Tabs.Where(tab => !tab.IsStartPage).ToArray();
        var operation = Guid.NewGuid();

        device.Send(new BeginDeletingSpace(device.Workspace, window, removed.Id, operation));

        var heirID = device.Space(window);
        Assert.NotEqual(removed.Id, heirID);
        var heir = core.Current.Spaces.Single(space => space.Id == heirID);
        var copies = kept.Select(tab => BeginDeletingSpace.CopyOf(operation, tab.Id)).ToArray();
        var carried = heir.ArchivedTabs.Where(entry => copies.Contains(entry.Tab.Id)).ToArray();
        Assert.Equal(kept.Length, carried.Length);
        Assert.Equal(kept.Select(tab => tab.Url).Order(), carried.Select(entry => entry.Tab.Url).Order());
        Assert.All(carried, entry => {
            Assert.Equal(ArchiveReason.Closed, entry.Reason);
            Assert.Equal(TabPlacement.Current, entry.Tab.Placement);
            Assert.Null(entry.Tab.FolderId);
            Assert.Null(entry.Tab.SplitGroupId);
        });

        // Reopen Closed Tab brings them back in the Space that took them,
        // even while the removed Space is still being erased.
        device.Clock.Now += TimeSpan.FromMinutes(1);
        device.Send(new ReopenClosedTab(device.Workspace, window, heirID));
        var reopened = core.Current.Spaces.Single(space => space.Id == heirID);
        Assert.All(copies, copy => Assert.Contains(reopened.Tabs, tab => tab.Id == copy));
    }

    [Fact]
    public void BeginningARemovalAgainCarriesNothingTwice() {
        using var device = new TestDevice(MaximalDocument());
        var core = device.Authority;
        TestGrants.UnlockGuarded(device.Send, device.Workspace, core.Current);
        var removed = core.Current.Spaces.First(space =>
            !core.Current.Leads(space.Id) && core.Current.PendingDeletion(space.Id) is null && space.Tabs.Count > 0);
        var window = device.Open(removed.Id);
        var operation = Guid.NewGuid();
        device.Send(new BeginDeletingSpace(device.Workspace, window, removed.Id, operation));
        var heirID = device.Space(window);
        var count = core.Current.Spaces.Single(space => space.Id == heirID).ArchivedTabs.Count;

        device.Send(new BeginDeletingSpace(device.Workspace, window, removed.Id, operation));

        Assert.Equal(count, core.Current.Spaces.Single(space => space.Id == heirID).ArchivedTabs.Count);
    }
}
