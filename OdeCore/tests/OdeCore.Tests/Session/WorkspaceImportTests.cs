using System.Text;
using System.Text.Json.Nodes;

using OdeCore.Application;
using OdeCore.Contracts;
using OdeCore.Domain;

using Xunit;

namespace OdeCore.Tests;

/// Imports into the persistent workspace: what each kind creates, which Space
/// the importing window shows, the identities sync reads as global, where each
/// imported tab came from, what is on disk when an import returns, and the
/// rules that refuse one.
public sealed partial class BrowserContractsTests {
    /// Spaces in the stored format, as a review or manual setup carries them.
    private static byte[] ImportedSpaces(params JsonNode[] spaces) =>
        Encoding.UTF8.GetBytes(new JsonArray([.. spaces.Select(space => space.DeepClone())]).ToJsonString());

    /// Spaces as `ImportSpaces` carries them, read from the stored format.
    private static IReadOnlyList<SpaceState> ReadSpaces(params JsonNode[] spaces) =>
        NativeWorkspaceImport.Decoded(ImportedSpaces(spaces));

    /// A stored-format Space with its own identities, named `name`, holding `tabs`.
    private static JsonObject ImportedSpace(string name, params JsonObject[] tabs) => new() {
        ["id"] = SwiftId(Guid.NewGuid()),
        ["profile"] = new JsonObject { ["id"] = Guid.NewGuid().ToString().ToUpperInvariant() },
        ["name"] = name,
        ["symbol"] = "globe",
        ["accent"] = "indigo",
        ["tabs"] = new JsonArray([.. tabs]),
        ["folders"] = new JsonArray(),
        ["history"] = new JsonArray(),
        ["archivedTabs"] = new JsonArray()
    };

    /// A stored-format open tab at `url` in `placement`, in `folder` when named.
    private static JsonObject ImportedTab(string url, string placement = "current", Guid? folder = null) {
        var tab = new JsonObject {
            ["id"] = SwiftId(Guid.NewGuid()),
            ["title"] = url,
            ["url"] = url,
            ["placement"] = placement,
            ["lastActivatedAt"] = 800000000.0
        };
        if (placement != "current") tab["savedURL"] = url;
        if (folder is { } id) tab["folderID"] = SwiftId(id);
        return tab;
    }

    private static SpaceCustomization Customization(string name, string symbol = "star") =>
        new(name, symbol, SpaceAccent.Teal, SpaceBranding.Normalized(StoredSessionCodec.DecodeBranding(new JsonObject())));

    private static Guid TabId(JsonNode tab) => Guid.Parse(tab["id"]!["rawValue"]!.GetValue<string>());

    /// The flow the last `SetupFlowChanged` among `changes` published.
    private static SetupFlowState Flowing(IReadOnlyList<Change> changes) =>
        Assert.IsType<SetupFlowChanged>(changes.Last(change => change is SetupFlowChanged)).Flow!;

    /// Opens setup over `device`'s workspace and reviews `spaces`, as Arc
    /// brought them.
    private static SetupImportReview Reviewing(TestDevice device, params JsonNode[] spaces) {
        device.Send(new StartSetup(device.Workspace, SetupEntry.ImportBrowser));
        device.Send(new OfferImportSources([ImportSource.Arc]));
        device.Send(new ContinueImport());
        return Flowing(device.Send(new ReviewImport(ImportSource.Arc, ReadSpaces(spaces), []))).Review!;
    }

    [Fact]
    public void ASpaceHoldingNothingStartsLeftOutAndTakesNoRoom() {
        var session = SavedSession().Document["session"]!;
        using var device = new TestDevice(session);
        var full = ImportedSpace("Full", ImportedTab("https://full.example/"));
        var empty = ImportedSpace("Empty");
        var review = Reviewing(device, empty, full);
        Assert.False(review.Spaces.Single(space => space.Source.Id == SpaceId(empty)).Included);
        Assert.True(review.Spaces.Single(space => space.Source.Id == SpaceId(full)).Included);
    }

    [Fact]
    public void AnEmptySpaceCanBeIncludedInReviewAndImportedWithItsOwnLook() {
        var session = SavedSession().Document["session"]!;
        using var device = new TestDevice(session);
        var window = device.Showing(session);
        var trips = ImportedSpace("Trips");
        var archive = ImportedSpace("Archive");
        var review = Reviewing(device, trips, archive);
        Assert.All(review.Spaces, space => Assert.False(space.Included));

        device.Send(new IncludeImportSpace(SpaceId(trips), Included: true));
        device.Send(new CustomizeImportSpace(SpaceId(trips), Customization("Trips", "airplane")));
        device.Send(new BeginImportCommit());
        device.Send(new ImportReviewedSpaces(device.Workspace, window));

        var imported = Assert.Single(device.Authority.Current.Spaces, space => space.Id == SpaceId(trips));
        Assert.Equal(("Trips", "airplane"), (imported.Settings.Name, imported.Settings.Symbol));
        Assert.True(Assert.Single(imported.Tabs).IsStartPage);
        Assert.DoesNotContain(device.Authority.Current.Spaces, space => space.Id == SpaceId(archive));
        var finished = Flowing(device.Send(new FinishImportCommit(PasswordCount: 0, UnsavedPasswordCount: 0)));
        Assert.Equal((SetupStep.Complete, new SetupSummary(IsImport: true, TabCount: 0, PasswordCount: 0, SpaceCount: 1, UnsavedPasswordCount: 0)),
            (finished.Step, finished.Summary));

        // Including an empty Space as a new Space respects SessionState.MaximumSpaces.
        var nonDisposable = SavedSession().Document["session"]!.AsObject();
        nonDisposable.Remove("disposableSeedMarker");
        using var fullDevice = new TestDevice(nonDisposable);
        var fullWindow = fullDevice.Showing(nonDisposable);
        for (int index = fullDevice.Authority.Current.Spaces.Count; index < SessionState.MaximumSpaces; index++)
            fullDevice.Send(new CreateSpace(fullDevice.Workspace, fullWindow, Guid.NewGuid()));
        var capped = ImportedSpace("ExtraEmpty");
        var fullReview = Reviewing(fullDevice, capped);
        Assert.Equal(0, fullReview.NewSpaceCapacity);
        var afterAttempt = Flowing(fullDevice.Send(new IncludeImportSpace(SpaceId(capped), Included: true))).Review!;
        Assert.False(afterAttempt.Spaces.Single().Included);
    }

    [Fact]
    public void AReviewedImportKeepsItsTabGroupsAndTheSplitsThatStillHoldTogether() {
        var session = SavedSession().Document["session"]!;
        using var device = new TestDevice(session);
        var window = device.Showing(session);
        Guid group = Guid.NewGuid(), kept = Guid.NewGuid(), broken = Guid.NewGuid();
        JsonObject InSplit(JsonObject tab, Guid split) {
            tab["splitGroupID"] = SwiftId(split);
            return tab;
        }
        var moved = InSplit(ImportedTab("https://broken-two.example/"), broken);
        var space = ImportedSpace("Grouped", ImportedTab("https://group-one.example/", folder: group),
            ImportedTab("https://group-two.example/", folder: group), InSplit(ImportedTab("https://left.example/"), kept),
            InSplit(ImportedTab("https://right.example/"), kept), InSplit(ImportedTab("https://broken-one.example/"), broken), moved);
        space["folders"] = new JsonArray(new JsonObject { ["id"] = SwiftId(group), ["title"] = "Research", ["location"] = "current" });
        space["splitGroups"] = new JsonArray(new JsonObject { ["id"] = SwiftId(kept) }, new JsonObject { ["id"] = SwiftId(broken) });
        Reviewing(device, space);
        // Saving one tab of a split leaves its other tab on its own.
        device.Send(new PlaceImportTab(SpaceId(space), TabId(moved), TabPlacement.Saved));
        device.Send(new BeginImportCommit());

        device.Send(new ImportReviewedSpaces(device.Workspace, window));

        var grouped = device.Authority.Current.Spaces.Single(candidate => candidate.Settings.Name == "Grouped");
        var research = Assert.Single(grouped.Folders, folder => folder.Title == "Research");
        Assert.Equal(TabPlacement.Current, research.Location);
        // Imported folders arrive closed.
        Assert.True(research.IsCollapsed);
        Assert.Equal(["https://group-one.example/", "https://group-two.example/"],
            grouped.Tabs.Where(tab => tab.FolderId == research.Id).Select(tab => tab.Url));
        var split = Assert.Single(grouped.SplitGroups);
        Assert.Equal(["https://left.example/", "https://right.example/"], grouped.Tabs.Where(tab => tab.SplitGroupId == split.Id).Select(tab => tab.Url));
        Assert.All(grouped.Tabs.Where(tab => tab.Url!.Contains("broken", StringComparison.Ordinal)), tab => Assert.Null(tab.SplitGroupId));
        // The import counts as using the open tabs it brings, however long ago
        // the other browser last showed them, so cleanup leaves them open.
        Assert.All(grouped.Tabs.Where(tab => tab.Placement == TabPlacement.Current),
            tab => Assert.InRange(tab.LastActivatedAt, device.Clock.Now.AddMilliseconds(-1), device.Clock.Now.AddMilliseconds(1)));
    }

    [Fact]
    public void AReviewedSpaceJoiningAnotherBringsOnlyTheTabsItHasRoomFor() {
        var fixture = SavedSession();
        var session = fixture.Document["session"]!.AsObject();
        session.Remove("disposableSeedMarker");
        using var device = new TestDevice(session);
        var window = device.Showing(session);
        int held = device.Authority.Current.Spaces.Single(space => space.Id == fixture.Space).Tabs.Count;
        int room = BrowserTabCollection.MaximumTabs - held;
        // A saved tab is the first to stay behind; an open one comes along.
        var joining = ImportedSpace("reading", [.. Enumerable.Range(0, room).Select(index => ImportedTab($"https://saved.example/{index}", "saved")),
            ImportedTab("https://open.example/")]);
        Reviewing(device, joining);
        device.Send(new BeginImportCommit());

        device.Send(new ImportReviewedSpaces(device.Workspace, window));

        var reading = device.Authority.Current.Spaces.Single(space => space.Id == fixture.Space);
        Assert.Equal(BrowserTabCollection.MaximumTabs, reading.Tabs.Count);
        Assert.Contains(reading.Tabs, tab => tab.Url == "https://open.example/");
        Assert.DoesNotContain(reading.Tabs, tab => tab.SavedUrl == $"https://saved.example/{room - 1}");
    }

    [Fact]
    public void AFileImportAddsItsSpacesWholeGivingCollidingRecordsNewIdentities() {
        var session = SavedSession().Document["session"]!;
        using var device = new TestDevice(session);
        var window = device.Showing(session);
        var original = device.Authority.Current.Spaces[0];
        // The file holds this session's own Space, as an export of it does.
        var changes = device.Send(new ImportSpaces(device.Workspace, window, ReadSpaces(session["spaces"]![0]!)));

        var current = device.Authority.Current;
        Assert.Equal((original.Id, original.Tabs[0].Id, original.Folders[0].Id, original.History[0].Id),
            (current.Spaces[0].Id, current.Spaces[0].Tabs[0].Id, current.Spaces[0].Folders[0].Id, current.Spaces[0].History[0].Id));
        var imported = current.Spaces[1];
        Assert.NotEqual(original.Id, imported.Id);
        Assert.NotEqual(original.ProfileId, imported.ProfileId);
        Assert.Equal(original.Settings.Name, imported.Settings.Name);
        // Folder and history identities are global in sync, so the copy takes new ones.
        Assert.NotEqual(original.Folders[0].Id, imported.Folders[0].Id);
        Assert.NotEqual(original.History[0].Id, imported.History[0].Id);
        var tab = Assert.Single(imported.Tabs);
        Assert.NotEqual(original.Tabs[0].Id, tab.Id);
        Assert.Equal(imported.Folders[0].Id, tab.FolderId);
        // The imported tab wears the image of the tab it came from; the file
        // left the session's own tabs as they were.
        Assert.Equal([new ImportedTab(tab.Id, 0, original.Tabs[0].Id)], changes.OfType<TabsImported>().Single().Tabs);
        Assert.DoesNotContain(changes, change => change is TabCopied);
        // A file that fits beside a first launch's Spaces keeps them disposable.
        Assert.NotNull(current.DisposableSeedMarker);
        Assert.Equal((imported.Id, (Guid?)tab.Id), (device.Space(window), device.Tab(window, imported.Id)));

        // One that does not fit beside them takes their place, as a reviewed import does.
        var full = ReadSpaces([.. Enumerable.Range(0, SessionState.MaximumSpaces)
            .Select(index => ImportedSpace($"Many {index}", ImportedTab($"https://many.example/{index}")))]);
        device.Send(new ImportSpaces(device.Workspace, window, full));
        Assert.Equal((SessionState.MaximumSpaces, (Guid?)null), (device.Authority.Current.Spaces.Count,
            device.Authority.Current.DisposableSeedMarker));
    }

    /// Spaces that shared one session where they came from come in as one
    /// group: the first brought leads, a Sub-Space leaves the pinned tabs the
    /// primary holds to it and keeps its own as saved tabs, and one the review
    /// separates comes in alone, as it was.
    [Fact]
    public void SpacesThatSharedASessionComeInAsOneGroupUnlessTheReviewSeparatesThem() {
        var session = SavedSession().Document["session"]!.AsObject();
        session.Remove("disposableSeedMarker");
        using var device = new TestDevice(session);
        var window = device.Showing(session);
        var work = ImportedSpace("Work", ImportedTab("https://favorite.example/", "pinned"), ImportedTab("https://work.example/"));
        var client = ImportedSpace("Client", ImportedTab("https://favorite.example/", "pinned"),
            ImportedTab("https://own-pin.example/", "pinned"), ImportedTab("https://client.example/"));
        var school = ImportedSpace("School", ImportedTab("https://favorite.example/", "pinned"), ImportedTab("https://school.example/"));
        foreach (var joined in new[] { client, school }) {
            joined["primarySpaceID"] = work["id"]!.DeepClone();
            joined["sharedProfileID"] = work["profile"]!["id"]!.DeepClone();
            joined["membershipModifiedAt"] = 800000000.0;
        }
        Reviewing(device, work, client, school);
        device.Send(new SeparateImportSpace(SpaceId(school)));
        device.Send(new BeginImportCommit());

        var changes = device.Send(new ImportReviewedSpaces(device.Workspace, window));

        var current = device.Authority.Current;
        SpaceState Named(string name) => current.Spaces.Single(space => space.Settings.Name == name);
        var (leader, member, alone) = (Named("Work"), Named("Client"), Named("School"));
        Assert.Null(leader.Membership);
        Assert.Equal((leader.Id, leader.ProfileId), (member.Membership!.PrimaryId, member.ProfileId));
        Assert.Equal([("https://own-pin.example/", TabPlacement.Saved), ("https://client.example/", TabPlacement.Current)],
            member.Tabs.Select(tab => (tab.Url, tab.Placement)));
        // The pin that became a saved tab still wears the image it came with.
        Assert.Contains(changes.OfType<TabsImported>().Single().Tabs, imported => imported.TabId == member.Tabs[0].Id);
        Assert.Null(alone.Membership);
        Assert.NotEqual(leader.ProfileId, alone.ProfileId);
        Assert.Equal(TabPlacement.Pinned, alone.Tabs[0].Placement);
    }

    /// When the review brings one of the Spaces that shared a session where
    /// they came from into an existing Space, the others join that Space's
    /// group, which stays as it was: they browse with its session, take its
    /// settings and its primary's pinned tabs, and open with it where it is
    /// open. Their passwords go once to the group's primary.
    [Fact]
    public void SpacesThatSharedASessionJoinTheGroupOfTheExistingSpaceOneOfThemJoins() {
        var (reading, notes) = (Fixed(5_100), Fixed(5_101));
        var session = SessionOf(Locked(SpaceOf(reading, Fixed(5_190), "Reading",
                tabs: [TabOf(Fixed(5_110), "Mail", "https://mail.example/", placement: "pinned")])),
            SpaceOf(notes, Fixed(5_191), "Notes", tabs: [TabOf(Fixed(5_111))]));
        using var device = new TestDevice(session);
        var window = device.Showing(session);
        Unlock(device.Send, device.Workspace, reading);
        device.Send(new JoinSpace(device.Workspace, notes, reading));
        var work = ImportedSpace("Work", ImportedTab("https://mail.example/", "pinned"), ImportedTab("https://own-pin.example/", "pinned"),
            ImportedTab("https://shared.example/"));
        var merged = ImportedSpace("notes", ImportedTab("https://notes.example/"));
        var design = ImportedSpace("Design", ImportedTab("https://shared.example/design"));
        foreach (var member in new[] { merged, design }) {
            member["primarySpaceID"] = work["id"]!.DeepClone();
            member["sharedProfileID"] = work["profile"]!["id"]!.DeepClone();
            member["membershipModifiedAt"] = 800000000.0;
        }

        var review = Reviewing(device, work, merged, design);
        Assert.Equal((null, notes, null), (review.Spaces[0].DestinationId, review.Spaces[1].DestinationId, review.Spaces[2].DestinationId));
        Assert.All(review.Spaces, space => Assert.Equal(reading, space.JoinsGroupOf));
        device.Send(new BeginImportCommit());
        device.Send(new ImportReviewedSpaces(device.Workspace, window));

        var current = device.Authority.Current;
        var primary = current.Space(reading)!;
        SpaceState Named(string name) => current.Spaces.Single(space => space.Settings.Name == name);
        Assert.Equal([reading, notes, SpaceId(work), SpaceId(design)], current.GroupOf(reading)!.Members.Select(member => member.Id));
        Assert.All(current.GroupOf(reading)!.Members, member => Assert.Equal(primary.ProfileId, member.ProfileId));
        Assert.Null(primary.Membership);
        Assert.True(Named("Work").Settings.RequiresAuthentication);
        Assert.Equal([("https://own-pin.example/", TabPlacement.Saved), ("https://shared.example/", TabPlacement.Current)],
            Named("Work").Tabs.Select(tab => (tab.Url, tab.Placement)));
        // The group stays open here, so its new Sub-Spaces open with it.
        device.Send(new RenameTab(device.Workspace, SpaceId(work), Named("Work").Tabs[1].Id, "Renamed"));
        ImportPasswordSource[] passwords = [new("Arc", "shared.example"), new("Arc", "notes.example")];
        Assert.Equal([[reading], [reading]],
            device.Query(new ImportPasswordDestinations(device.Workspace, passwords)).Routes.Select(route => route.SpaceIds));
    }

    [Fact]
    public void AReviewedImportJoinsTheSpaceItNamesAndMakesTheRestNewSpaces() {
        var fixture = SavedSession();
        var session = fixture.Document["session"]!.AsObject();
        session.Remove("disposableSeedMarker");
        var saved = session["spaces"]![0]!["tabs"]![0]!;
        using var device = new TestDevice(session);
        var window = device.Showing(session);
        var folder = Guid.NewGuid();
        // Joins "Reading": its "articles" folder matches the Space's "Articles",
        // and pinned tabs past the limit move to the overflow folder.
        var pinned = Enumerable.Range(0, TabPlacement.PinnedCapacity + 1)
            .Select(index => ImportedTab($"https://pin.example/{index}", "pinned")).ToArray();
        var joining = ImportedSpace("reading",
            [ImportedTab("https://example.com/article#one"), ImportedTab("https://new.example/", "saved", folder), .. pinned]);
        joining["folders"] = new JsonArray(new JsonObject { ["id"] = SwiftId(folder), ["title"] = " articles ", ["location"] = "saved" },
            new JsonObject { ["id"] = SwiftId(Guid.NewGuid()), ["title"] = "Unused", ["location"] = "saved" });
        var moved = ImportedTab("https://moved.example/");
        var fresh = ImportedSpace("Travel", moved, ImportedTab("https://left.example/"));
        var dropped = ImportedSpace("Dropped", ImportedTab("https://dropped.example/"));
        // The review joins "Reading" and leaves out the tab it holds.
        var review = Reviewing(device, joining, fresh, dropped);
        Assert.Equal(fixture.Space, review.Spaces[0].DestinationId);
        Assert.Equal(joining["tabs"]!.AsArray().Skip(1).Select(tab => TabId(tab!)), review.Spaces[0].IncludedTabIds);
        device.Send(new CustomizeImportSpace(SpaceId(fresh), Customization("Trips", "airplane")));
        device.Send(new IncludeImportTabs(SpaceId(fresh), [TabId(fresh["tabs"]![1]!)], Included: false));
        device.Send(new PlaceImportTab(SpaceId(fresh), TabId(moved), TabPlacement.Pinned));
        device.Send(new IncludeImportSpace(SpaceId(dropped), Included: false));
        device.Send(new BeginImportCommit());

        var changes = device.Send(new ImportReviewedSpaces(device.Workspace, window));

        var current = device.Authority.Current;
        Assert.Equal(2, current.Spaces.Count);
        var reading = current.Spaces[0];
        Assert.Equal(fixture.Space, reading.Id);
        Assert.Equal(TabId(saved), reading.Tabs[0].Id);
        var overflow = reading.Folders.Single(candidate => candidate.Title == NativeWorkspaceImport.OverflowFolderTitle);
        Assert.True(overflow.IsCollapsed);
        Assert.Equal(2, reading.Folders.Count);
        Assert.Equal(reading.Folders[0].Id, reading.Tabs.Single(tab => tab.Url == "https://new.example/").FolderId);
        Assert.Equal(TabPlacement.PinnedCapacity, reading.Tabs.Count(tab => tab.Placement == TabPlacement.Pinned));
        Assert.Equal(overflow.Id, reading.Tabs.Single(tab => tab.Url == $"https://pin.example/{TabPlacement.PinnedCapacity}").FolderId);
        var trips = current.Spaces[1];
        Assert.Equal(("Trips", "airplane"), (trips.Settings.Name, trips.Settings.Symbol));
        var pinnedTrip = Assert.Single(trips.Tabs);
        Assert.Equal((TabId(moved), TabPlacement.Pinned, TabPlacement.Pinned.ImportedSymbol, "https://moved.example/"),
            (pinnedTrip.Id, pinnedTrip.Placement, pinnedTrip.Symbol, pinnedTrip.SavedUrl));
        Assert.Contains(new ImportedTab(TabId(moved), 1, TabId(moved)), changes.OfType<TabsImported>().Single().Tabs);
        Assert.Equal(reading.Id, device.Space(window));
        Assert.Equal(TabId(moved), device.Tab(window, trips.Id));
        // An import asked for from the app ends on what it did.
        var finished = Flowing(device.Send(new FinishImportCommit(PasswordCount: 2, UnsavedPasswordCount: 1)));
        Assert.Equal((SetupStep.Complete, new SetupSummary(IsImport: true, TabCount: TabPlacement.PinnedCapacity + 3, PasswordCount: 2, SpaceCount: 2, UnsavedPasswordCount: 1)),
            (finished.Step, finished.Summary));
    }

    [Fact]
    public void AManualSetupAddsItsNewSpacesRenamesTheRestTakesItsOrderAndEnds() {
        var fixture = SavedSession();
        var session = fixture.Document["session"]!;
        using var device = new TestDevice(session);
        var window = device.Showing(session);
        var existing = device.Authority.Current.Spaces[0];
        device.Send(new StartSetup(device.Workspace, SetupEntry.ManualSetup));
        var created = Drafted(device.Send(new AddSetupSpace())).Spaces[1].SpaceId;
        device.Send(new CustomizeSetupSpace(created, Customization("Work")));
        device.Send(new CustomizeSetupSpace(existing.Id, Customization("Reading")));
        device.Send(new MoveSetupSpace(created, existing.Id));

        var changes = device.Send(new ApplyManualSetup(device.Workspace, window));

        var current = device.Authority.Current;
        Assert.Null(current.DisposableSeedMarker);
        Assert.Equal([created, existing.Id], current.Spaces.Select(space => space.Id));
        Assert.DoesNotContain(current.Spaces[0].Tabs, tab => tab.Url is not null);
        Assert.Equal(existing.Tabs, current.Spaces[1].Tabs);
        Assert.Equal(("Work", "Reading"), (current.Spaces[0].Settings.Name, current.Spaces[1].Settings.Name));
        // The window shows the first Space the setup brought, and the setup ends.
        Assert.Equal(created, device.Space(window));
        Assert.Contains(new SetupDraftChanged(null), changes);
        Assert.IsType<NoManualSetup>(Assert.Throws<Rejected>(() => device.Send(new ApplyManualSetup(device.Workspace, window))).Rejection);
    }

    [Fact]
    public void AnImportIsOnDiskWithItsJournalBeforeItReturnsOrNothingChanges() {
        using var directory = new StorageDirectory();
        var document = SavedSession().Document["session"]!.AsObject();
        document.Remove("disposableSeedMarker");
        using var app = new OdeApp(new AppConfiguration(directory.Path, DevicePlatform.Desktop));
        var answered = app.Send(Adoption(document));
        var (workspace, opened) = TestWorkspaces.OpenStored(app);
        var session = app.Workspace(workspace);
        var sync = app.StoredSync!;
        sync.Flush();
        _ = DrainLaunch(app, [.. answered, .. opened]);
        var import = new ImportSpaces(workspace, Guid.NewGuid(), ReadSpaces(ImportedSpace("Imported", ImportedTab("https://imported.example/"))));
        var (stored, staged, kept) = (StoredParts(directory.File), sync.Snapshot, session.Current);

        RefuseWrites(directory.File, "journal");
        Assert.IsType<SaveFailed>(Assert.Throws<Rejected>(() => app.Send(import)).Rejection);
        Assert.Same(kept, session.Current);
        Assert.Same(staged, sync.Snapshot);
        AssertSameParts(stored, StoredParts(directory.File));

        AcceptWrites(directory.File);
        app.Send(import);
        Assert.Equal(2, session.Current.Spaces.Count);
        var parts = StoredParts(directory.File);
        Assert.True(parts["core"].AsSpan().SequenceEqual(session.Checkpoint().Read("core")));
        Assert.True(parts["journal"].AsSpan().SequenceEqual(sync.Snapshot.Read()));
    }

    [Fact]
    public void AnImportIsRefusedWithTheRuleItBreaksAndChangesNothing() {
        var fixture = SavedSession();
        var session = fixture.Document["session"]!.AsObject();
        using var device = new TestDevice(session);
        var window = device.Showing(session);
        var kept = device.Authority.Current;
        Rejection Refusal(Intent intent) => Assert.Throws<Rejected>(() => device.Send(intent)).Rejection;
        var space = ImportedSpace("Imported", ImportedTab("https://imported.example/"));

        Assert.Equal(new NoSetup(), Refusal(new ImportReviewedSpaces(device.Workspace, window)));
        var group = SwiftId(Guid.NewGuid());
        var split = ImportedSpace("Split", ImportedTab("https://one.example/"), ImportedTab("https://two.example/", "saved"));
        foreach (var tab in split["tabs"]!.AsArray()) tab!["splitGroupID"] = group.DeepClone();
        Assert.Equal(new InvalidImport(ImportFlaw.MalformedSplit), Refusal(new ImportSpaces(device.Workspace, window, ReadSpaces(split))));
        Assert.Equal(new SpaceLimitReached(SessionState.MaximumSpaces), Refusal(new ImportSpaces(device.Workspace, window,
            ReadSpaces([.. Enumerable.Range(0, SessionState.MaximumSpaces + 1).Select(_ => ImportedSpace("Many"))]))));
        Reviewing(device, space);
        device.Send(new IncludeImportSpace(SpaceId(space), Included: false));
        Assert.Equal(new NoIncludedSpaces(), Refusal(new BeginImportCommit()));
        Assert.Equal(new NoIncludedSpaces(), Refusal(new ImportReviewedSpaces(device.Workspace, window)));
        device.Send(new ContinueImport());
        Assert.Equal(new InvalidImport(ImportFlaw.UnpairedChoices), Refusal(new ReviewImport(ImportSource.Arc, ReadSpaces(space, space), [])));
        Assert.Equal(new NoManualSetup(), Refusal(new ApplyManualSetup(device.Workspace, window)));
        var borrowing = device.Borrow(session["spaces"]![0]!);
        Assert.Equal(new PersistentWorkspaceRequired(borrowing), Refusal(new ImportSpaces(borrowing, window, ReadSpaces(space))));
        Assert.Same(kept, device.Authority.Current);

        Reviewing(device, space);
        device.Send(new CreateSpace(device.Workspace, window, Guid.NewGuid()));
        device.Send(new BeginDeletingSpace(device.Workspace, window, fixture.Space, Guid.NewGuid()));
        kept = device.Authority.Current;
        Assert.Equal(new SpaceBeingDeleted(fixture.Space), Refusal(new ImportReviewedSpaces(device.Workspace, window)));
        Assert.Same(kept, device.Authority.Current);
        // A manual setup leaves out a Space going away.
        Assert.DoesNotContain(Drafted(device.Send(new StartSetup(device.Workspace, SetupEntry.ManualSetup))).Spaces,
            draft => draft.SpaceId == fixture.Space);
    }

    [Fact]
    public void AReviewedImportKeepsTabOriginsWhenGroupingMovesSpacesWithDifferentTabCounts() {
        var session = SavedSession().Document["session"]!.AsObject();
        using var device = new TestDevice(session);
        var window = device.Showing(session);
        var primary = ImportedSpace("Primary", ImportedTab("https://primary.example/"));
        var separate = ImportedSpace("Separate", ImportedTab("https://separate.example/one"),
            ImportedTab("https://separate.example/two"), ImportedTab("https://separate.example/three"));
        var member = ImportedSpace("Member", ImportedTab("https://member.example/one"), ImportedTab("https://member.example/two"));
        member["primarySpaceID"] = primary["id"]!.DeepClone();
        member["sharedProfileID"] = primary["profile"]!["id"]!.DeepClone();
        member["membershipModifiedAt"] = 800000000.0;
        var sources = ReadSpaces(primary, separate, member);
        Reviewing(device, primary, separate, member);
        var import = new ImportReviewedSpaces(device.Workspace, window);

        var before = device.Authority.Current;
        var preview = device.Query(new ImportPreview(import));

        Assert.Same(before, device.Authority.Current);
        Assert.Equal(["Primary", "Member", "Separate"], preview.Session.Spaces.Select(space => space.Settings.Name));
        Assert.Equal(6, preview.Imported.Count);
        foreach (var imported in preview.Imported) {
            var source = sources[imported.Source].Tabs.Single(tab => tab.Id == imported.SourceTabId);
            var destination = preview.Session.Spaces.SelectMany(space => space.Tabs).Single(tab => tab.Id == imported.TabId);
            Assert.Equal(source.Url, destination.Url);
        }
        device.Send(new BeginImportCommit());
        device.Send(import);
        Assert.Equal(StoredSessionCodec.Encode(preview.Session).ToJsonString(),
            StoredSessionCodec.Encode(device.Authority.Current).ToJsonString());
        Assert.Equal(SpaceId(primary), device.Space(window));
        foreach (var space in preview.Session.Spaces)
            Assert.Equal(space.Tabs[0].Id, device.Tab(window, space.Id));
    }

    [Fact]
    public void AReviewStartsFromTheWorkspaceAndThePreviewIsWhatTheImportCommits() {
        var fixture = SavedSession();
        var session = fixture.Document["session"]!.AsObject();
        using var device = new TestDevice(session);
        var window = device.Showing(session);
        var existing = device.Authority.Current.Spaces[0];
        var duplicate = ImportedTab("https://example.com/article#one");
        var space = ImportedSpace(" READING ", duplicate, ImportedTab("https://fresh.example/"));

        // Over a first launch's disposable Spaces, everything imports into new Spaces.
        Assert.Null(Reviewing(device, space).Spaces.Single().DestinationId);
        // A manual setup that adds nothing still ends the first launch's disposable state.
        device.Send(new StartSetup(device.Workspace, SetupEntry.ManualSetup));
        device.Send(new ApplyManualSetup(device.Workspace, window));
        var reviewed = Reviewing(device, space).Spaces.Single();
        Assert.Equal((SpaceId(space), (Guid?)existing.Id), (reviewed.Source.Id, reviewed.DestinationId));
        Assert.Equal([TabId(duplicate)], reviewed.DuplicateTabIds);
        Assert.Equal([TabId(space["tabs"]![1]!)], reviewed.IncludedTabIds);
        Assert.Equal([existing.Tabs[0].Id], reviewed.MatchedTabIds);
        device.Send(new CustomizeImportSpace(SpaceId(space), Customization("Reading")));
        device.Send(new BeginImportCommit());

        var import = new ImportReviewedSpaces(device.Workspace, window);
        var preview = device.Query(new ImportPreview(import));
        var before = device.Authority.Current;
        Assert.Same(before, device.Authority.Current);
        device.Send(import);
        Assert.Equal(StoredSessionCodec.Encode(preview.Session).ToJsonString(), StoredSessionCodec.Encode(device.Authority.Current).ToJsonString());
        Assert.Equal([TabId(space["tabs"]![1]!)], preview.Imported.Select(tab => tab.SourceTabId));
    }

    /// Writes a synthetic Arc `StorableSidebar.json` with shared default-profile
    /// Spaces and an unshared custom-profile Space, each holding `favoriteCount`
    /// favorites on its profile plus Space-owned saved and open tabs.
    private static string WriteSyntheticArcSidebar(BrowserDataFolder folder, int favoriteCount, string[] sharedNames,
        string? unsharedName = null, string? subSpaceOwnSavedUrlMatchingFav = null) {
        JsonArray items = [];
        void AddItem(string id, JsonObject body) {
            items.Add((JsonNode)id);
            items.Add((JsonNode)body);
        }
        void AddTab(string id, string title, string url) => AddItem(id, new JsonObject {
            ["id"] = id,
            ["data"] = new JsonObject {
                ["tab"] = new JsonObject {
                    ["savedTitle"] = title,
                    ["savedURL"] = url,
                    ["timeLastActiveAt"] = 812486952
                }
            }
        });
        void AddContainer(string id, IEnumerable<string> children) => AddItem(id, new JsonObject {
            ["id"] = id,
            ["childrenIds"] = new JsonArray([.. children.Select(child => (JsonNode)child)]),
            ["data"] = new JsonObject { ["itemContainer"] = new JsonObject() }
        });

        var sharedFavIds = Enumerable.Range(1, favoriteCount).Select(index => $"shared-fav-{index:D2}").ToArray();
        for (int index = 1; index <= favoriteCount; index++)
            AddTab(sharedFavIds[index - 1], $"Shared Fav {index:D2}", $"https://fav{index:D2}.work.example/");
        AddContainer("fav-root-default", sharedFavIds);

        JsonArray spaces = [];
        JsonArray topApps = [new JsonObject { ["default"] = true }, (JsonNode)"fav-root-default"];

        for (int index = 0; index < sharedNames.Length; index++) {
            string name = sharedNames[index];
            string slug = $"shared-{index}";
            string savedId = $"{slug}-saved";
            string openId = $"{slug}-open";
            AddTab(savedId, $"{name} Saved", $"https://{slug}.saved.example/");
            AddTab(openId, $"{name} Open", $"https://{slug}.open.example/");
            List<string> pinnedChildren = [savedId];
            if (index == 1 && subSpaceOwnSavedUrlMatchingFav is not null) {
                string notesTab = $"{slug}-notes-tab";
                string notesFolder = $"{slug}-notes-folder";
                AddTab(notesTab, $"{name} Notes Copy", subSpaceOwnSavedUrlMatchingFav);
                AddItem(notesFolder, new JsonObject {
                    ["id"] = notesFolder,
                    ["title"] = NativeWorkspaceImport.OverflowFolderTitle,
                    ["childrenIds"] = new JsonArray((JsonNode)notesTab),
                    ["data"] = new JsonObject { ["list"] = new JsonObject() }
                });
                pinnedChildren.Add(notesFolder);
            }
            AddContainer($"{slug}-pinned", pinnedChildren);
            AddContainer($"{slug}-unpinned", [openId]);
            spaces.Add((JsonNode)$"{slug}-space");
            spaces.Add((JsonNode)new JsonObject {
                ["id"] = $"{slug}-space",
                ["title"] = name,
                ["containerIDs"] = new JsonArray("pinned", $"{slug}-pinned", "unpinned", $"{slug}-unpinned"),
                ["profile"] = new JsonObject { ["default"] = true }
            });
        }

        if (unsharedName is not null) {
            var unsharedFavIds = Enumerable.Range(1, favoriteCount).Select(index => $"unshared-fav-{index:D2}").ToArray();
            for (int index = 1; index <= favoriteCount; index++)
                AddTab(unsharedFavIds[index - 1], $"Personal Fav {index:D2}", $"https://pfav{index:D2}.personal.example/");
            AddContainer("fav-root-p1", unsharedFavIds);
            AddTab("p1-saved", $"{unsharedName} Saved", "https://personal.saved.example/");
            AddTab("p1-open", $"{unsharedName} Open", "https://personal.open.example/");
            AddContainer("p1-pinned", ["p1-saved"]);
            AddContainer("p1-unpinned", ["p1-open"]);
            JsonObject customProfile() => new() {
                ["custom"] = new JsonObject {
                    ["_0"] = new JsonObject { ["machineID"] = "m1", ["directoryBasename"] = "Profile 1" }
                }
            };
            topApps.Add((JsonNode)customProfile());
            topApps.Add((JsonNode)"fav-root-p1");
            spaces.Add((JsonNode)"personal-space");
            spaces.Add((JsonNode)new JsonObject {
                ["id"] = "personal-space",
                ["title"] = unsharedName,
                ["containerIDs"] = new JsonArray("pinned", "p1-pinned", "unpinned", "p1-unpinned"),
                ["profile"] = customProfile()
            });
        }

        var sidebar = new JsonObject {
            ["sidebar"] = new JsonObject {
                ["containers"] = new JsonArray(new JsonObject {
                    ["items"] = items,
                    ["spaces"] = spaces,
                    ["topAppsContainerIDs"] = topApps
                })
            }
        };
        return folder.Write("StorableSidebar.json", sidebar.ToJsonString());
    }

    [Theory]
    [InlineData(24)]
    [InlineData(25)]
    [InlineData(40)]
    public void ArcSharedSubSpacesDoNotDuplicateOverflowFavoritesPastCapacity(int favoriteCount) {
        using var folder = new BrowserDataFolder();
        string sidebar = WriteSyntheticArcSidebar(folder, favoriteCount, ["Work", "SubWork", "SubWorkTwo"], unsharedName: "Personal");
        var seed = SavedSession().Document["session"]!;
        using var device = new TestDevice(seed);
        var window = device.Showing(seed);

        var read = device.Query(new ReadImport(ImportSource.Arc, [new("arc", "Arc", null, sidebar)]));
        device.Send(new StartSetup(device.Workspace, SetupEntry.ImportBrowser));
        device.Send(new OfferImportSources([ImportSource.Arc]));
        device.Send(new ContinueImport());
        device.Send(new ReviewImport(ImportSource.Arc, read.Spaces, [], read.Extensions, read.LeftOut, Profiles: read.Profiles));
        device.Send(new BeginImportCommit());
        device.Send(new ImportReviewedSpaces(device.Workspace, window));

        var session = device.Authority.Current;
        var work = session.Spaces.Single(space => space.Settings.Name == "Work");
        var subWork = session.Spaces.Single(space => space.Settings.Name == "SubWork");
        var subWorkTwo = session.Spaces.Single(space => space.Settings.Name == "SubWorkTwo");
        var personal = session.Spaces.Single(space => space.Settings.Name == "Personal");
        int expectedOverflow = Math.Max(0, favoriteCount - TabPlacement.PinnedCapacity);
        var expectedWorkFavorites = Enumerable.Range(1, favoriteCount).Select(index => $"https://fav{index:D2}.work.example/").ToArray();

        // Primary Work holds all favorites without data loss: 24 pinned plus any overflow in "Imported Pinned Tabs".
        Assert.Equal(TabPlacement.PinnedCapacity, work.Tabs.Count(tab => tab.Placement == TabPlacement.Pinned));
        var workOverflow = work.Folders.SingleOrDefault(candidate => candidate.Title == NativeWorkspaceImport.OverflowFolderTitle);
        if (expectedOverflow == 0) {
            Assert.Null(workOverflow);
        } else {
            Assert.NotNull(workOverflow);
            Assert.Equal(expectedOverflow, work.Tabs.Count(tab => tab.FolderId == workOverflow!.Id));
        }
        var workFavoriteUrls = work.Tabs
            .Where(tab => tab.Placement == TabPlacement.Pinned || (workOverflow is not null && tab.FolderId == workOverflow.Id))
            .Select(tab => tab.Url)
            .ToArray();
        Assert.Equal(expectedWorkFavorites, workFavoriteUrls);
        Assert.Contains(work.Tabs, tab => tab.Url == "https://shared-0.saved.example/" && tab.Placement == TabPlacement.Saved);
        Assert.Contains(work.Tabs, tab => tab.Url == "https://shared-0.open.example/" && tab.Placement == TabPlacement.Current);

        // Shared Sub-Spaces carry zero duplicate pinned or overflow favorites and no empty overflow folder.
        foreach (var (member, slug) in new[] { (subWork, "shared-1"), (subWorkTwo, "shared-2") }) {
            Assert.Equal((work.Id, work.ProfileId), (member.Membership!.PrimaryId, member.ProfileId));
            Assert.DoesNotContain(member.Tabs, tab => tab.Placement == TabPlacement.Pinned);
            Assert.DoesNotContain(member.Folders, candidate => candidate.Title == NativeWorkspaceImport.OverflowFolderTitle);
            Assert.DoesNotContain(member.Tabs, tab => expectedWorkFavorites.Contains(tab.Url));
            Assert.Equal(
                [($"https://{slug}.saved.example/", TabPlacement.Saved), ($"https://{slug}.open.example/", TabPlacement.Current)],
                member.Tabs.Select(tab => (tab.Url, tab.Placement)));
        }

        // Unshared Personal Space preserves its own 24 pinned + overflow behavior unchanged.
        Assert.Null(personal.Membership);
        Assert.NotEqual(work.ProfileId, personal.ProfileId);
        Assert.Equal(TabPlacement.PinnedCapacity, personal.Tabs.Count(tab => tab.Placement == TabPlacement.Pinned));
        var personalOverflow = personal.Folders.SingleOrDefault(candidate => candidate.Title == NativeWorkspaceImport.OverflowFolderTitle);
        if (expectedOverflow == 0) {
            Assert.Null(personalOverflow);
        } else {
            Assert.NotNull(personalOverflow);
            Assert.Equal(expectedOverflow, personal.Tabs.Count(tab => tab.FolderId == personalOverflow!.Id));
        }
        Assert.Contains(personal.Tabs, tab => tab.Url == "https://personal.saved.example/" && tab.Placement == TabPlacement.Saved);
        Assert.Contains(personal.Tabs, tab => tab.Url == "https://personal.open.example/" && tab.Placement == TabPlacement.Current);
    }

    [Fact]
    public void ArcSharedSubSpaceOverflowFavoritesKeepNoDataLossWhenSeparatedExcludedOrUncheckedOnPrimary() {
        using var folder = new BrowserDataFolder();
        string fav25Url = "https://fav25.work.example/";
        string fav26Url = "https://fav26.work.example/";
        string sidebar = WriteSyntheticArcSidebar(folder, favoriteCount: 26, ["Work", "SubWork", "Separated"],
            subSpaceOwnSavedUrlMatchingFav: fav26Url);

        // Case 1: Separated Sub-Space keeps all 26 favorites; shared SubWork keeps a favorite omitted from Work
        // and keeps a manual copy of a shared URL in a folder with the overflow title.
        var seed = SavedSession().Document["session"]!;
        using (var device = new TestDevice(seed)) {
            var window = device.Showing(seed);
            var read = device.Query(new ReadImport(ImportSource.Arc, [new("arc", "Arc", null, sidebar)]));
            var workSource = read.Spaces.Single(space => space.Settings.Name == "Work");
            var separatedSource = read.Spaces.Single(space => space.Settings.Name == "Separated");
            var workFav25 = workSource.Tabs.Single(tab => tab.Url == fav25Url);

            device.Send(new StartSetup(device.Workspace, SetupEntry.ImportBrowser));
            device.Send(new OfferImportSources([ImportSource.Arc]));
            device.Send(new ContinueImport());
            device.Send(new ReviewImport(ImportSource.Arc, read.Spaces, [], read.Extensions, read.LeftOut, Profiles: read.Profiles));
            device.Send(new SeparateImportSpace(separatedSource.Id));
            device.Send(new IncludeImportTabs(workSource.Id, [workFav25.Id], Included: false));
            device.Send(new BeginImportCommit());
            device.Send(new ImportReviewedSpaces(device.Workspace, window));

            var session = device.Authority.Current;
            var work = session.Spaces.Single(space => space.Settings.Name == "Work");
            var subWork = session.Spaces.Single(space => space.Settings.Name == "SubWork");
            var separated = session.Spaces.Single(space => space.Settings.Name == "Separated");

            // Separated Space stays unshared and keeps 24 pinned + 2 overflow favorites.
            Assert.Null(separated.Membership);
            Assert.Equal(TabPlacement.PinnedCapacity, separated.Tabs.Count(tab => tab.Placement == TabPlacement.Pinned));
            var separatedOverflow = Assert.Single(separated.Folders, candidate => candidate.Title == NativeWorkspaceImport.OverflowFolderTitle);
            Assert.Equal([fav25Url, fav26Url], separated.Tabs.Where(tab => tab.FolderId == separatedOverflow.Id).Select(tab => tab.Url));

            // SubWork drops fav26 (present in Work's overflow) but keeps fav25 (excluded from Work) and its own saved copy.
            Assert.Equal(work.Id, subWork.Membership!.PrimaryId);
            Assert.DoesNotContain(subWork.Tabs, tab => tab.Placement == TabPlacement.Pinned);
            Assert.Single(subWork.Tabs, tab => tab.Url == fav26Url);
            var subOverflow = Assert.Single(subWork.Folders, candidate => candidate.Symbol == NativeWorkspaceImport.OverflowFolderSymbol);
            Assert.Equal([fav25Url], subWork.Tabs.Where(tab => tab.FolderId == subOverflow.Id).Select(tab => tab.Url));
            var notes = Assert.Single(subWork.Folders, candidate => candidate.Id != subOverflow.Id
                && candidate.Title == NativeWorkspaceImport.OverflowFolderTitle);
            Assert.Equal([fav26Url], subWork.Tabs.Where(tab => tab.FolderId == notes.Id).Select(tab => tab.Url));
        }

        // Case 2: Excluding primary Work promotes SubWork to leader with all 26 favorites intact.
        using (var device = new TestDevice(seed)) {
            var window = device.Showing(seed);
            var read = device.Query(new ReadImport(ImportSource.Arc, [new("arc", "Arc", null, sidebar)]));
            var workSource = read.Spaces.Single(space => space.Settings.Name == "Work");

            device.Send(new StartSetup(device.Workspace, SetupEntry.ImportBrowser));
            device.Send(new OfferImportSources([ImportSource.Arc]));
            device.Send(new ContinueImport());
            device.Send(new ReviewImport(ImportSource.Arc, read.Spaces, [], read.Extensions, read.LeftOut, Profiles: read.Profiles));
            device.Send(new IncludeImportSpace(workSource.Id, Included: false));
            device.Send(new BeginImportCommit());
            device.Send(new ImportReviewedSpaces(device.Workspace, window));

            var session = device.Authority.Current;
            var subWork = session.Spaces.Single(space => space.Settings.Name == "SubWork");
            var separated = session.Spaces.Single(space => space.Settings.Name == "Separated");

            Assert.Null(subWork.Membership);
            Assert.Equal(TabPlacement.PinnedCapacity, subWork.Tabs.Count(tab => tab.Placement == TabPlacement.Pinned));
            var subOverflow = Assert.Single(subWork.Folders, candidate => candidate.Symbol == NativeWorkspaceImport.OverflowFolderSymbol);
            Assert.Equal([fav25Url, fav26Url], subWork.Tabs.Where(tab => tab.FolderId == subOverflow.Id).Select(tab => tab.Url));
            // Separated remained in the group and now joins SubWork with zero duplicate overflow favorites.
            Assert.Equal(subWork.Id, separated.Membership!.PrimaryId);
            Assert.DoesNotContain(separated.Tabs, tab => tab.Placement == TabPlacement.Pinned);
            Assert.DoesNotContain(separated.Folders, candidate => candidate.Title == NativeWorkspaceImport.OverflowFolderTitle);
        }
    }
}
