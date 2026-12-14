using System.Text.Json.Nodes;

using OdeCore.Application;
using OdeCore.Contracts;
using OdeCore.Domain;

using Xunit;

namespace OdeCore.Tests;

public sealed partial class BrowserContractsTests {
    [Fact]
    public void SetSplitArrangementUpdatesGroupAndMergesIndependentlyByClock() {
        var f = SavedSession();
        var session = f.Document["session"]!;
        var spaceNode = session["spaces"]![0]!;
        var first = spaceNode["tabs"]![0]!.DeepClone();
        var second = first.DeepClone();
        var groupId = Guid.NewGuid();
        var firstId = Guid.NewGuid();
        var secondId = Guid.NewGuid();
        first["id"] = SwiftId(firstId);
        first["placement"] = "current";
        first["folderID"] = null;
        first["savedURL"] = null;
        first["splitGroupID"] = SwiftId(groupId);
        second["id"] = SwiftId(secondId);
        second["placement"] = "current";
        second["folderID"] = null;
        second["savedURL"] = null;
        second["splitGroupID"] = SwiftId(groupId);
        spaceNode["tabs"]!.AsArray().Add(first);
        spaceNode["tabs"]!.AsArray().Add(second);

        using var device = new TestDevice(session);
        device.Clock.Now = device.Clock.Now.AddMinutes(1);
        device.Send(new NameSplit(device.Workspace, f.Space, groupId, "Research"));
        device.Clock.Now = device.Clock.Now.AddMinutes(1);
        device.Send(new SetSplitArrangement(device.Workspace, f.Space, groupId, SplitArrangement.Rows));

        var updated = Assert.Single(device.Authority.Current.Spaces[0].SplitGroups, g => g.Id == groupId);
        Assert.Equal(SplitArrangement.Rows, updated.EffectiveArrangement);
        Assert.NotNull(updated.ArrangementModifiedAt);

        var olderRow = updated with {
            CustomTitle = "Older Name",
            TitleModifiedAt = updated.TitleModifiedAt!.Value.AddMinutes(-5),
            Arrangement = SplitArrangement.Grid,
            ArrangementModifiedAt = updated.ArrangementModifiedAt!.Value.AddMinutes(-5)
        };
        var merged = Assert.Single(SplitGroupState.Merged([olderRow, updated]));
        Assert.Equal("Research", merged.CustomTitle);
        Assert.Equal(SplitArrangement.Rows, merged.EffectiveArrangement);

        var encoded = StoredSessionCodec.Encode(merged);
        Assert.Equal("rows", encoded[StoredSessionCodec.Key.Arrangement]!.GetValue<string>());
        Assert.Equal(SplitArrangement.Rows, StoredSessionCodec.DecodeSplitGroup(encoded).Arrangement);

        var defaultEncoded = StoredSessionCodec.Encode(new SplitGroupState(groupId));
        Assert.Null(defaultEncoded[StoredSessionCodec.Key.Arrangement]);
        Assert.Null(defaultEncoded[StoredSessionCodec.Key.ArrangementModifiedAt]);
        Assert.Equal(SplitArrangement.Columns, StoredSessionCodec.DecodeSplitGroup(defaultEncoded).EffectiveArrangement);
    }

    [Fact]
    public void ArrangeWindowSplitCreatesTwoThreeAndFourPaneLayoutsAndRejectsStartPages() {
        var f = SavedSession();
        var session = f.Document["session"]!;
        var tabs = session["spaces"]![0]!["tabs"]!.AsArray();
        var template = tabs[0]!.DeepClone();
        var t1 = Guid.NewGuid();
        var t2 = Guid.NewGuid();
        var t3 = Guid.NewGuid();
        var t4 = Guid.NewGuid();
        var startId = Guid.NewGuid();
        foreach (var (id, url, title) in new[] {
            (t1, (string?)"https://example.com/1", "One"),
            (t2, "https://example.com/2", "Two"),
            (t3, "https://example.com/3", "Three"),
            (t4, "https://example.com/4", "Four"),
            (startId, null, "Start Page")
        }) {
            var item = template.DeepClone();
            item["id"] = SwiftId(id);
            item["url"] = url;
            item["title"] = title;
            item["placement"] = "current";
            item["folderID"] = null;
            item["savedURL"] = null;
            item["splitGroupID"] = null;
            tabs.Add(item);
        }

        using var device = new TestDevice(session);
        var startWindow = device.Open(f.Space, (f.Space, startId));
        Assert.Equal(startId, Assert.IsType<WebPagesOnly>(Assert.Throws<Rejected>(() =>
            device.Send(new ArrangeWindowSplit(device.Workspace, startWindow, f.Space, SplitArrangement.Rows, 2))).Rejection).TabId);

        var window = device.Open(f.Space, (f.Space, t1));
        device.Send(new ArrangeWindowSplit(device.Workspace, window, f.Space, SplitArrangement.Rows, 2));
        var space = device.Authority.Current.Spaces[0];
        var g1 = space.Tabs.Single(t => t.Id == t1).SplitGroupId!.Value;
        Assert.Equal([t1, t2], space.Tabs.Where(t => t.SplitGroupId == g1).Select(t => t.Id).ToArray());
        Assert.Equal(SplitArrangement.Rows, space.SplitGroups.Single(g => g.Id == g1).EffectiveArrangement);
        Assert.Equal(t1, device.Tab(window, f.Space));

        device.Send(new ArrangeWindowSplit(device.Workspace, window, f.Space, SplitArrangement.Grid, 4));
        space = device.Authority.Current.Spaces[0];
        Assert.Equal([t1, t2, t3, t4], space.Tabs.Where(t => t.SplitGroupId == g1).Select(t => t.Id).ToArray());
        Assert.Equal(SplitArrangement.Grid, space.SplitGroups.Single(g => g.Id == g1).EffectiveArrangement);
    }

    [Fact]
    public void ArrangeWindowSplitRejectsLoneTabWithNoCandidatesAndRoundTripsSyncAndPortability() {
        var f = SavedSession();
        var session = f.Document["session"]!;
        var spaceNode = session["spaces"]![0]!;
        var lone = spaceNode["tabs"]![0]!.DeepClone();
        var loneId = Guid.NewGuid();
        lone["id"] = SwiftId(loneId);
        lone["placement"] = "current";
        lone["folderID"] = null;
        lone["savedURL"] = null;
        lone["splitGroupID"] = null;
        spaceNode["tabs"] = new JsonArray(lone);

        using var device = new TestDevice(session);
        var window = device.Open(f.Space, (f.Space, loneId));
        Assert.Equal(BrowserTabCollection.MaximumSplitMembers, Assert.IsType<SplitNeedsTwoTabs>(Assert.Throws<Rejected>(() =>
            device.Send(new ArrangeWindowSplit(device.Workspace, window, f.Space, SplitArrangement.Columns, 2))).Rejection).Limit);

        var now = DateTimeOffset.Parse("2026-12-10T12:00:00Z");
        var copiedPayload = new SplitGroupPayload(loneId, "Synced", null, null, null, null, null, SplitArrangement.Grid,
            new SyncTime(StoredSessionCodec.Seconds(now)));
        var encoded = copiedPayload.Encode(SyncPayloadForm.Cloud);
        Assert.Equal("grid", encoded[StoredSessionCodec.Key.Arrangement]!.GetValue<string>());
        var repacked = Assert.Single(SplitGroupPayload.Normalized(new JsonArray(encoded), SyncPayloadForm.Cloud));
        Assert.Equal(SplitArrangement.Grid, repacked.Arrangement);

        var dataSplit = BrowserDataSplit.From(new SplitGroupState(loneId, Arrangement: SplitArrangement.Rows, ArrangementModifiedAt: now));
        var written = dataSplit.Write();
        Assert.Equal("rows", written["arrangement"]!.GetValue<string>());
        Assert.Equal(SplitArrangement.Rows, dataSplit.Materialize(loneId).EffectiveArrangement);
    }

    [Fact]
    public void DropIntoSplitSetsRequestedArrangement() {
        var f = SavedSession();
        var session = f.Document["session"]!;
        var tabs = session["spaces"]![0]!["tabs"]!.AsArray();
        var t1 = Guid.NewGuid();
        var t2 = Guid.NewGuid();
        foreach (var (id, title) in new[] { (t1, "Target"), (t2, "Joiner") }) {
            var item = tabs[0]!.DeepClone();
            item["id"] = SwiftId(id);
            item["placement"] = "current";
            item["folderID"] = null;
            item["savedURL"] = null;
            item["splitGroupID"] = null;
            item["title"] = title;
            tabs.Add(item);
        }

        using var device = new TestDevice(session);
        var window = device.Open(f.Space, (f.Space, t1));
        device.Send(new DropIntoSplit(device.Workspace, window, f.Space,
            new TabSelection([t2], [], [t2]), t1, 0, SplitArrangement.Rows));

        var space = device.Authority.Current.Spaces[0];
        var groupId = space.Tabs.Single(t => t.Id == t1).SplitGroupId!.Value;
        Assert.Equal(SplitArrangement.Rows, space.SplitGroups.Single(g => g.Id == groupId).EffectiveArrangement);
    }
}
