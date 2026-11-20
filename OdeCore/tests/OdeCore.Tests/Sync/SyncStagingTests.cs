using System.Text.Json.Nodes;

using OdeCore.Application;
using OdeCore.Contracts;

using Xunit;

namespace OdeCore.Tests;

public sealed partial class BrowserContractsTests {
    /// A persistent session that syncs, after its launch stage.
    private static (NativeSessionAuthority Session, NativeSyncAuthority Sync) Syncing(JsonNode session) {
        var owner = TestWorkspaces.Session(session);
        return (owner, Syncing(owner));
    }

    /// A sync component `owner` stages into, with the launch stage run.
    private static NativeSyncAuthority Syncing(NativeSessionAuthority owner) {
        var sync = new NativeSyncAuthority(NativeSyncJournal.Fresh(Guid.NewGuid()));
        owner.AttachSync(sync);
        sync.Flush();
        return sync;
    }

    /// Renames `tab` in the session's first Space through the session's own
    /// handler, where a device routes the intent.
    private static void Rename(NativeSessionAuthority owner, JsonNode session, Guid tab, string title) =>
        owner.Handle(new RenameTab(Guid.Empty, SpaceId(session["spaces"]![0]!), tab, title), DateTimeOffset.UtcNow, new TestIds());

    [Fact]
    public void EditsInQuickSuccessionStageOnceWithTheNewestSession() {
        var fixture = SavedSession(); var session = fixture.Document["session"]!.AsObject();
        session.Remove("disposableSeedMarker");
        var (owner, sync) = Syncing(session);
        var launched = JsonNode.Parse(sync.Snapshot.Read())!;
        Assert.NotEmpty(launched["records"]!.AsArray());

        foreach (var title in new[] { "One", "Two", "Three" }) Rename(owner, session, fixture.Tab, title);
        sync.Flush();

        var journal = JsonNode.Parse(sync.Snapshot.Read())!;
        var tab = journal["records"]!.AsArray().Single(record => record!["id"]!["kind"]!.GetValue<string>() == "tab")!;
        Assert.Equal("Three", tab["payload"]!["value"]!["customTitle"]!.GetValue<string>());
        Assert.Equal(launched["logicalClock"]!.GetValue<ulong>() + 1, journal["logicalClock"]!.GetValue<ulong>());
    }

    [Fact]
    public void TheEditsOfOneHostTurnStageOnceTheTurnEnds() {
        var fixture = SavedSession(); var session = fixture.Document["session"]!.AsObject();
        session.Remove("disposableSeedMarker");
        using var app = new OdeApp();
        var owner = app.Workspace(TestWorkspaces.Open(app, session));
        var sync = Syncing(owner);
        _ = app.Drain();
        var launched = sync.Snapshot;

        foreach (var title in new[] { "One", "Two" }) Rename(owner, session, fixture.Tab, title);
        Thread.Sleep(400);
        Assert.Same(launched, sync.Snapshot);

        app.EndTurn();
        var staged = DrainUntil(app, changes => changes.OfType<SyncJournalChanged>().Any());
        Assert.Single(staged.OfType<SyncJournalChanged>());
        Assert.NotSame(launched, sync.Snapshot);
        var tab = JsonNode.Parse(sync.Snapshot.Read())!["records"]!.AsArray()
            .Single(record => record!["id"]!["kind"]!.GetValue<string>() == "tab")!;
        Assert.Equal("Two", tab["payload"]!["value"]!["customTitle"]!.GetValue<string>());
    }

    [Fact]
    public void ARecordAnEarlierEditOfABurstRemovedIsDeletedForThatEditsReason() {
        var fixture = SavedSession(); var session = fixture.Document["session"]!.AsObject();
        session.Remove("disposableSeedMarker");
        using var device = new TestDevice(session);
        var (owner, sync) = (device.Authority, Syncing(device.Authority));
        var folder = Guid.NewGuid();
        device.Send(new CreateFolder(device.Workspace, fixture.Space, folder, TabPlacement.Saved, null, "Doomed",
            FolderState.DefaultColor, "folder", [], LeavesSplits: false));
        sync.Flush();
        JsonNode FolderRecord() => JsonNode.Parse(sync.Snapshot.Read())!["records"]!.AsArray().Single(record =>
            record!["id"]!["kind"]!.GetValue<string>() == "folder" && Guid.Parse(record["id"]!["value"]!.GetValue<string>()) == folder)!;
        Assert.NotNull(FolderRecord()["payload"]);

        // The rename is the newest edit, but it did not remove the folder.
        device.Send(new DeleteFolder(device.Workspace, fixture.Space, folder));
        Rename(owner, session, fixture.Tab, "Renamed after the deletion");
        sync.Flush();

        Assert.Equal("explicitDelete", FolderRecord()["tombstone"]!["reason"]!.GetValue<string>());
    }

    [Fact]
    public void ADisposableSeedSessionNeverStages() {
        var fixture = SavedSession(); var session = fixture.Document["session"]!;
        Assert.NotNull(session["disposableSeedMarker"]);
        var (owner, sync) = Syncing(session);

        Rename(owner, session, fixture.Tab, "Seeded edit");
        sync.Flush();

        Assert.Empty(JsonNode.Parse(sync.Snapshot.Read())!["records"]!.AsArray());
    }

    [Fact]
    public void StagingIsSkippedWhileSyncIsOffAndCatchesUpWithAllEditsAndDeletionsOnceTurnedOn() {
        using var directory = new StorageDirectory();
        var fixture = SavedSession();
        var document = fixture.Document["session"]!.AsObject();
        document.Remove("disposableSeedMarker");
        var spaceA = fixture.Space;
        var spaceB = Guid.NewGuid();
        var folderToDelete = Guid.NewGuid();
        var folderToRename = Guid.NewGuid();
        var currentTab = Guid.NewGuid();
        var secondSpace = document["spaces"]![0]!.DeepClone().AsObject();
        secondSpace["id"] = SwiftId(spaceB);
        secondSpace["profile"]!["id"] = Guid.NewGuid().ToString();
        secondSpace["tabs"] = new JsonArray();
        secondSpace["folders"] = new JsonArray();
        secondSpace["history"] = new JsonArray();
        document["spaces"]!.AsArray().Add(secondSpace);
        document["spaces"]![0]!["folders"]!.AsArray().Add(FolderOf(folderToDelete, "Delete Me"));
        document["spaces"]![0]!["folders"]!.AsArray().Add(FolderOf(folderToRename, "Before Folder"));
        document["spaces"]![0]!["tabs"]!.AsArray().Add(TabOf(currentTab, "Close Me", "https://example.com/close", activated: 100));

        using var app = new OdeApp(new AppConfiguration(directory.Path, DevicePlatform.Desktop));
        _ = DrainUntil(app, changes => changes.OfType<Saved>().Any(), app.Send(Adoption(document)));
        using (var connection = SqliteConnection.Open(directory.File, Sqlite.OpenReadWrite)) {
            foreach (var operation in new[] { "INSERT", "UPDATE" }) {
                connection.Execute($"CREATE TRIGGER log_{operation} AFTER {operation} ON checkpoint WHEN NEW.part NOT LIKE 'log.%' "
                    + "BEGIN INSERT INTO checkpoint(part, data) VALUES ('log.' || NEW.part || '.' || hex(randomblob(8)), x'01'); END");
            }
        }

        // Disable sync before opening the workspace, as the host does at launch.
        app.Send(new ConfigureCloudSync(IsEnabled: false, CanReachCloud: true));
        var (workspace, _) = TestWorkspaces.OpenStored(app);
        var winId = Guid.NewGuid();
        app.Send(new OpenWindow(winId, workspace, Saved: true, null, spaceA, [], RestoresTabs: true));
        app.EndTurn();
        app.SettleSync();
        while (app.Query(new PendingSave()).Revision is not null) Thread.Sleep(2);

        Assert.DoesNotContain(StoredParts(directory.File).Keys, key => key.StartsWith("log.journal.", StringComparison.Ordinal));
        Assert.Empty(JsonNode.Parse(app.StoredSync!.Snapshot.Read())!["records"]!.AsArray());

        // Make opens, renames, closes, folder edits/deletes, and a StageWithSave move while staging is skipped.
        var openedTab = Guid.NewGuid();
        var createdFolder = Guid.NewGuid();
        app.Send(new OpenTab(workspace, winId, spaceA, openedTab, new TabContent("https://example.com/opened", null, null),
            TabPlacement.Current, null, Shows: true));
        app.Send(new RenameTab(workspace, spaceA, fixture.Tab, "Renamed Tab"));
        app.Send(new CloseTab(workspace, winId, spaceA, currentTab));
        app.Send(new CreateFolder(workspace, spaceA, createdFolder, TabPlacement.Saved, null, "Created Folder",
            FolderState.DefaultColor, "folder", [], LeavesSplits: false));
        app.Send(new RenameFolder(workspace, spaceA, folderToRename, "Renamed Folder"));
        app.Send(new DeleteFolder(workspace, spaceA, folderToDelete));
        app.Send(new MoveTabToSpace(workspace, winId, spaceA, openedTab, spaceB, TabPlacement.Current, null, null));
        app.EndTurn();
        app.SettleSync();
        while (app.Query(new PendingSave()).Revision is not null) Thread.Sleep(2);

        Assert.DoesNotContain(StoredParts(directory.File).Keys, key => key.StartsWith("log.journal.", StringComparison.Ordinal));
        Assert.Empty(JsonNode.Parse(app.StoredSync!.Snapshot.Read())!["records"]!.AsArray());

        // Turn sync on and confirm the journal catches up with every change and deletion.
        app.Send(new SetCloudSyncEnabled(true));
        app.EndTurn();
        app.SettleSync();
        _ = DrainUntil(app, changes => changes.OfType<SyncJournalChanged>().Any());
        while (app.Query(new PendingSave()).Revision is not null) Thread.Sleep(2);

        Assert.Contains(StoredParts(directory.File).Keys, key => key.StartsWith("log.journal.", StringComparison.Ordinal));
        var records = JsonNode.Parse(StoredParts(directory.File)["journal"])!["records"]!.AsArray();
        JsonNode? Find(string kind, Guid id) => records.SingleOrDefault(record =>
            record!["id"]!["kind"]!.GetValue<string>() == kind && Guid.Parse(record["id"]!["value"]!.GetValue<string>()) == id);

        Assert.Equal("Renamed Tab", Find("tab", fixture.Tab)!["payload"]!["value"]!["customTitle"]!.GetValue<string>());
        Assert.Equal(spaceB, Guid.Parse(Find("tab", openedTab)!["payload"]!["value"]!["spaceID"]!["rawValue"]!.GetValue<string>()));
        Assert.NotNull(Find("archive", currentTab)!["payload"]);
        Assert.Equal("Created Folder", Find("folder", createdFolder)!["payload"]!["value"]!["title"]!.GetValue<string>());
        Assert.Equal("Renamed Folder", Find("folder", folderToRename)!["payload"]!["value"]!["title"]!.GetValue<string>());
        Assert.Null(Find("folder", folderToDelete));

        // Now that `createdFolder` is in the journal, turn sync off again, delete it,
        // make a later edit, and verify turning sync back on emits its explicitDelete tombstone.
        app.Send(new SetCloudSyncEnabled(false));
        var clockBeforeDelete = JsonNode.Parse(app.StoredSync!.Snapshot.Read())!["logicalClock"]!.GetValue<ulong>();
        app.Send(new DeleteFolder(workspace, spaceA, createdFolder));
        app.Send(new RenameFolder(workspace, spaceA, folderToRename, "Renamed Again While Off"));
        app.EndTurn();
        app.SettleSync();
        while (app.Query(new PendingSave()).Revision is not null) Thread.Sleep(2);
        Assert.Equal(clockBeforeDelete, JsonNode.Parse(app.StoredSync!.Snapshot.Read())!["logicalClock"]!.GetValue<ulong>());

        app.Send(new SetCloudSyncEnabled(true));
        app.EndTurn();
        app.SettleSync();
        while (app.Query(new PendingSave()).Revision is not null) Thread.Sleep(2);

        records = JsonNode.Parse(StoredParts(directory.File)["journal"])!["records"]!.AsArray();
        Assert.Equal("Renamed Again While Off", Find("folder", folderToRename)!["payload"]!["value"]!["title"]!.GetValue<string>());
        Assert.Equal("explicitDelete", Find("folder", createdFolder)!["tombstone"]!["reason"]!.GetValue<string>());
    }

    [Fact]
    public void StagingIsSkippedWhenUnreachableOrUnentitledAndResumesWhenEntitlementIsGranted() {
        using var unreachableDir = new StorageDirectory();
        var document = SavedSession().Document["session"]!.AsObject();
        document.Remove("disposableSeedMarker");

        using (var unreachableApp = new OdeApp(new AppConfiguration(unreachableDir.Path, DevicePlatform.Desktop))) {
            _ = DrainUntil(unreachableApp, changes => changes.OfType<Saved>().Any(), unreachableApp.Send(Adoption(document)));
            unreachableApp.Send(new ConfigureCloudSync(IsEnabled: true, CanReachCloud: false, HasEntitlement: false));
            var (workspace, _) = TestWorkspaces.OpenStored(unreachableApp);
            var winId = Guid.NewGuid();
            unreachableApp.Send(new OpenWindow(winId, workspace, Saved: true, null, SpaceId(document["spaces"]![0]!), [], RestoresTabs: true));
            unreachableApp.Send(new OpenTab(workspace, winId, SpaceId(document["spaces"]![0]!), Guid.NewGuid(),
                new TabContent("https://example.com/isolated", null, null), TabPlacement.Current, null, Shows: true));
            unreachableApp.EndTurn();
            unreachableApp.SettleSync();
            while (unreachableApp.Query(new PendingSave()).Revision is not null) Thread.Sleep(2);
            Assert.Empty(JsonNode.Parse(unreachableApp.StoredSync!.Snapshot.Read())!["records"]!.AsArray());
        }

        using var unentitledDir = new StorageDirectory();
        using var app = new OdeApp(new AppConfiguration(unentitledDir.Path, DevicePlatform.Desktop));
        _ = DrainUntil(app, changes => changes.OfType<Saved>().Any(), app.Send(Adoption(document)));
        app.Send(new ConfigureCloudSync(IsEnabled: true, CanReachCloud: true, HasEntitlement: false));
        var (ws, _) = TestWorkspaces.OpenStored(app);
        var window = Guid.NewGuid();
        var space = SpaceId(document["spaces"]![0]!);
        app.Send(new OpenWindow(window, ws, Saved: true, null, space, [], RestoresTabs: true));
        var added = Guid.NewGuid();
        app.Send(new OpenTab(ws, window, space, added, new TabContent("https://example.com/unentitled", null, null),
            TabPlacement.Current, null, Shows: true));
        app.EndTurn();
        app.SettleSync();
        while (app.Query(new PendingSave()).Revision is not null) Thread.Sleep(2);
        Assert.Empty(JsonNode.Parse(app.StoredSync!.Snapshot.Read())!["records"]!.AsArray());

        var attempt = Assert.Single(app.Send(new StartCloudSync()).OfType<CloudSyncAdvanced>()).Steps.Single().Attempt;
        app.Send(new CloudEntitlementChecked(attempt, Granted: true));
        app.EndTurn();
        app.SettleSync();
        Assert.Contains(JsonNode.Parse(app.StoredSync!.Snapshot.Read())!["records"]!.AsArray(),
            record => Guid.Parse(record!["id"]!["value"]!.GetValue<string>()) == added);
    }
}
