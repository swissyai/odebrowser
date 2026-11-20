using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using System.Text.Json.Nodes;

using OdeCore.Application;
using OdeCore.Contracts;
using OdeCore.Domain;

using Xunit;

namespace OdeCore.Tests;

/// The session file the core owns: the format earlier releases wrote, what
/// is on disk when a call returns, and what a crash can and cannot lose.
public sealed unsafe partial class BrowserContractsTests {
    private static int wakes;

    /// A new directory the test owns, removed with everything in it.
    private sealed class StorageDirectory : IDisposable {
        public string Path { get; } = System.IO.Path.Combine(System.IO.Path.GetTempPath(), "crest-storage-" + Guid.NewGuid().ToString("N"));
        public string File => System.IO.Path.Combine(Path, SessionStorage.FileName);
        public string Recovery => System.IO.Path.Combine(Path, "session.recovery.sqlite");

        public StorageDirectory() => Directory.CreateDirectory(Path);

        public void Dispose() => Directory.Delete(Path, recursive: true);
    }

    private static Dictionary<string, byte[]> StoredParts(string file) {
        using var connection = SqliteConnection.Open(file, Sqlite.OpenReadOnly);
        return connection.Parts().ToDictionary(part => part, part => connection.Read(part)!, StringComparer.Ordinal);
    }

    private static void AssertSameParts(Dictionary<string, byte[]> expected, Dictionary<string, byte[]> actual) {
        Assert.Equal(expected.Keys.Order(StringComparer.Ordinal), actual.Keys.Order(StringComparer.Ordinal));
        foreach (var (part, bytes) in expected) Assert.True(bytes.AsSpan().SequenceEqual(actual[part]), $"{part} changed");
    }

    /// Writes a session file the way an earlier release did: one table, one
    /// row per part, storage version 1.
    private static void WriteStoredFile(string file, JsonObject session, JsonObject? journal, int version = 1) {
        using var connection = SqliteConnection.Open(file, Sqlite.OpenReadWrite | Sqlite.OpenCreate);
        connection.Execute("CREATE TABLE checkpoint (part TEXT PRIMARY KEY, data BLOB NOT NULL)");
        connection.Execute($"PRAGMA user_version={version}");
        var core = session.DeepClone().AsObject();
        foreach (var space in core["spaces"]!.AsArray()) {
            var id = Guid.Parse(space!["id"]!["rawValue"]!.GetValue<string>());
            connection.Write("history." + id.ToString("D").ToUpperInvariant(), Bytes(space["history"]!));
            space["history"] = new JsonArray();
        }
        connection.Write("core", Bytes(core));
        if (journal is not null) connection.Write("journal", Bytes(journal));
    }

    /// Makes the file refuse every write to `part`, as a full disk or a
    /// failing device refuses one mid-transaction.
    private static void RefuseWrites(string file, string part) {
        using var connection = SqliteConnection.Open(file, Sqlite.OpenReadWrite);
        foreach (var operation in new[] { "INSERT", "UPDATE" })
            connection.Execute($"CREATE TRIGGER refuse_{operation} BEFORE {operation} ON checkpoint WHEN NEW.part = '{part}' "
                + "BEGIN SELECT RAISE(ABORT, 'refused'); END");
    }

    private static void AcceptWrites(string file) {
        using var connection = SqliteConnection.Open(file, Sqlite.OpenReadWrite);
        connection.Execute("DROP TRIGGER refuse_INSERT");
        connection.Execute("DROP TRIGGER refuse_UPDATE");
    }

    private static JsonObject StoredCore(Dictionary<string, byte[]> parts) => JsonNode.Parse(parts["core"])!.AsObject();

    /// Makes every read of the device store fail, as a damaged or held store
    /// does, while the session beside it still reads; `RepairDeviceStore`
    /// undoes it, as the next launch finds a store that reads again.
    private static void BreakDeviceStore(string file) => RenameSetupColumn(file, "completed", "unreadable");

    private static void RepairDeviceStore(string file) => RenameSetupColumn(file, "unreadable", "completed");

    private static void RenameSetupColumn(string file, string from, string to) {
        using var connection = SqliteConnection.Open(file, Sqlite.OpenReadWrite);
        connection.Execute($"ALTER TABLE device_setup RENAME COLUMN {from} TO {to}");
    }

    private static DeviceRecords StoredDevice(string file) {
        using var connection = SqliteConnection.Open(file, Sqlite.OpenReadOnly);
        return connection.ReadDevice();
    }

    /// Opens the session `directory` holds as a launch does, with the changes
    /// the opening announced before anything else.
    private static (OdeApp App, Guid Workspace, IReadOnlyList<Change> Announced) Relaunched(StorageDirectory directory) {
        var app = new OdeApp(new AppConfiguration(directory.Path, DevicePlatform.Desktop));
        var announced = app.Drain();
        var (workspace, _) = TestWorkspaces.OpenStored(app);
        TestGrants.UnlockGuarded(app.Send, workspace, app.Workspace(workspace).Current);
        return (app, workspace, announced);
    }

    private static void SaveWindow(OdeApp app, Guid workspace, Guid window) {
        app.Send(new OpenWindow(window, workspace, Saved: true, null, null, [], RestoresTabs: true));
        _ = DrainUntil(app, _ => app.Query(new PendingSave()).Revision is null);
    }

    /// Gives an empty file `document` as its first session, as a launch does
    /// when the installed release kept that session whole, with `journal`.
    private static AdoptLegacySession Adoption(JsonObject document, JsonObject? journal = null) =>
        new(new LegacySession(Core: null, WholeGraph: Bytes(document), History: [], journal is null ? null : Bytes(journal)),
            Seed: null);

    /// Drains `app` until `done` holds for what arrived, starting from the
    /// changes an intent already `answered`: a change the core started
    /// before that intent returned travels in its answer instead.
    private static IReadOnlyList<Change> DrainUntil(OdeApp app, Func<IReadOnlyList<Change>, bool> done,
        IReadOnlyList<Change>? answered = null) {
        var drained = new List<Change>(answered ?? []);
        var deadline = DateTime.UtcNow.AddSeconds(10);
        while (!done(drained) && DateTime.UtcNow < deadline) {
            drained.AddRange(app.Drain());
            Thread.Sleep(5);
        }
        return drained;
    }

    /// Drains `app` until a launch over an adopted session has saved it and
    /// staged it. Attaching sync first announces the journal it found, which
    /// holds nothing to upload, and the launch stage announces what it staged
    /// after it, a drain later when the save already travelled in the answer.
    private static IReadOnlyList<Change> DrainLaunch(OdeApp app, IReadOnlyList<Change> answered) =>
        DrainUntil(app, changes => changes.OfType<Saved>().Any()
            && changes.Any(change => change is SyncJournalChanged { PendingRecords: > 0 }), answered);

    [UnmanagedCallersOnly(CallConvs = [typeof(CallConvCdecl)])]
    private static void CountWake(nint context) {
        Assert.Equal(42, context);
        Interlocked.Increment(ref wakes);
    }

    [Fact]
    public void ASessionTheInstalledAppWroteLoadsAndIsWrittenBackUnchanged() {
        using var directory = new StorageDirectory();
        File.Copy(Path.Combine(AppContext.BaseDirectory, "Storage", "Fixtures", "installed-session.sqlite"), directory.File);
        var original = StoredParts(directory.File);

        using (var app = new OdeApp(new AppConfiguration(directory.Path, DevicePlatform.Desktop))) {
            var spaces = StoredDocument(app)["spaces"]!.AsArray();
            Assert.Equal(["Work", "Personal"], spaces.Select(space => space!["name"]!.GetValue<string>()));
            Assert.Equal("deviceOwnerAuthentication", spaces[1]!["accessPolicy"]!.GetValue<string>());
            Assert.Equal([13, 12], spaces.Select(space => space!["history"]!.AsArray().Count));
            Assert.Equal([12, 8], spaces.Select(space => space!["tabs"]!.AsArray().Count));
            var journal = JsonNode.Parse(app.StoredSync!.Snapshot.Read())!;
            Assert.Equal(30, journal["records"]!.AsArray().Count);
            Assert.Equal(27, journal["pendingRecordIDs"]!.AsArray().Count);
        }

        // The launch save found nothing to change, and recovery kept the file as it was.
        AssertSameParts(original, StoredParts(directory.File));
        AssertSameParts(original, StoredParts(directory.Recovery));
    }

    [Fact]
    public void AcceptedEditsAreSavedBehindInOrderAndOnlyNewerRevisionsAreAnnounced() {
        using var directory = new StorageDirectory();
        var document = SavedSession().Document["session"]!.AsObject();
        using (var app = new OdeApp(new AppConfiguration(directory.Path, DevicePlatform.Desktop))) {
            Assert.Null(app.StoredSync);
            app.Send(Adoption(document));
            var workspace = TestWorkspaces.OpenStored(app).Workspace;
            for (int edit = 1; edit <= 20; edit++) app.Send(Renaming(workspace, document, $"Edit {edit}"));
            var announced = DrainUntil(app, changes => changes.OfType<Saved>().Any(saved => saved.Revision == 21));
            var saved = announced.OfType<Saved>().Select(change => change.Revision).ToArray();
            Assert.Equal(21, saved[^1]);
            Assert.Equal(saved.Order(), saved);
            Assert.Equal(saved.Distinct(), saved);
            Assert.DoesNotContain(announced, change => change is StorageFailed);
        }
        using var reopened = new OdeApp(new AppConfiguration(directory.Path, DevicePlatform.Desktop));
        var tabs = StoredDocument(reopened)["spaces"]![0]!["tabs"]!.AsArray();
        Assert.Equal("Edit 20", tabs[0]!["customTitle"]!.GetValue<string>());
    }

    [Fact]
    public void AskingWhatIsPendingRetriesASaveBehindThatFailed() {
        using var directory = new StorageDirectory();
        var document = SavedSession().Document["session"]!.AsObject();
        using var app = new OdeApp(new AppConfiguration(directory.Path, DevicePlatform.Desktop));
        _ = DrainUntil(app, changes => changes.OfType<Saved>().Any(), app.Send(Adoption(document)));
        var workspace = TestWorkspaces.OpenStored(app).Workspace;

        // The worker's write fails and leaves the edit unwritten, with no
        // later edit to wake it again.
        RefuseWrites(directory.File, "core");
        app.Send(Renaming(workspace, document, "Kept"));
        _ = DrainUntil(app, changes => changes.OfType<StorageFailed>().Any());
        AcceptWrites(directory.File);

        // A caller about to wait for the edit, as quitting does, has it written.
        long pending = Assert.NotNull(app.Query(new PendingSave()).Revision);
        var announced = DrainUntil(app, changes => changes.OfType<Saved>().Any(saved => saved.Revision >= pending));
        Assert.Contains(announced, change => change is Saved saved && saved.Revision >= pending);
        Assert.Null(app.Query(new PendingSave()).Revision);
        var stored = JsonNode.Parse(StoredParts(directory.File)["core"])!;
        Assert.Equal("Kept", stored["spaces"]![0]!["tabs"]![0]!["customTitle"]!.GetValue<string>());
    }

    [Fact]
    public void AnEditWritesOnlyThePartsItChanged() {
        using var directory = new StorageDirectory();
        var document = SavedSession().Document["session"]!.AsObject();
        using var app = new OdeApp(new AppConfiguration(directory.Path, DevicePlatform.Desktop));
        _ = DrainUntil(app, changes => changes.OfType<Saved>().Any(), app.Send(Adoption(document)));
        // Every write the core makes from here on leaves a `log.` row naming its part.
        using (var connection = SqliteConnection.Open(directory.File, Sqlite.OpenReadWrite)) {
            foreach (var operation in new[] { "INSERT", "UPDATE" })
                connection.Execute($"CREATE TRIGGER log_{operation} AFTER {operation} ON checkpoint WHEN NEW.part NOT LIKE 'log.%' "
                    + "BEGIN INSERT INTO checkpoint(part, data) VALUES ('log.' || NEW.part || '.' || hex(randomblob(8)), x'01'); END");
        }
        app.Send(Renaming(TestWorkspaces.OpenStored(app).Workspace, document, "Only the title"));
        _ = DrainUntil(app, changes => changes.OfType<Saved>().Any(saved => saved.Revision == 2));

        var written = StoredParts(directory.File).Keys.Where(part => part.StartsWith("log.", StringComparison.Ordinal))
            .Select(part => part["log.".Length..part.LastIndexOf('.')]).ToArray();
        Assert.Equal(["core"], written);
    }

    [Fact]
    public void ACommandStagedWithItsSaveIsOnDiskWithItsJournalBeforeItReturnsOrNeitherChanges() {
        using var directory = new StorageDirectory();
        var document = SavedSession().Document["session"]!.AsObject();
        document.Remove("disposableSeedMarker");
        var second = document["spaces"]![0]!.DeepClone().AsObject();
        second["id"] = SwiftId(Guid.NewGuid()); second["profile"]!["id"] = Guid.NewGuid().ToString();
        second["tabs"] = new JsonArray(); second["folders"] = new JsonArray(); second["history"] = new JsonArray();
        document["spaces"]!.AsArray().Add(second);
        using var app = new OdeApp(new AppConfiguration(directory.Path, DevicePlatform.Desktop));
        var answered = app.Send(Adoption(document));
        var (workspace, opened) = TestWorkspaces.OpenStored(app);
        var session = app.Workspace(workspace);
        var sync = app.StoredSync!;
        sync.Flush();
        var launched = DrainLaunch(app, [.. answered, .. opened]);
        Assert.Contains(launched, change => change is SyncJournalChanged { PendingRecords: > 0 });
        var deleting = SpaceId(second);
        var operation = Guid.NewGuid();
        app.Send(new BeginDeletingSpace(workspace, Guid.NewGuid(), deleting, operation));
        // The deletion is on disk before the platform erases the profile's data.
        Assert.NotNull(JsonNode.Parse(StoredParts(directory.File)["core"])!["spaceDeletions"]);
        app.Send(new DeleteProfileData(Guid.NewGuid(), Guid.Parse(second["profile"]!["id"]!.GetValue<string>()), Ephemeral: false));
        var staged = sync.Snapshot;
        var before = StoredParts(directory.File);

        // The platform erased the profile's data; the removal is on disk with
        // its journal when the intent returns, or neither changes.
        RefuseWrites(directory.File, "journal");
        Assert.IsType<SaveFailed>(Assert.Throws<Rejected>(() =>
            app.Send(new FinishDeletingSpace(workspace, Guid.NewGuid(), deleting, operation))).Rejection);
        Assert.Equal(2UL, session.Revision);
        Assert.Same(staged, sync.Snapshot);
        AssertSameParts(before, StoredParts(directory.File));

        AcceptWrites(directory.File);
        app.Send(new FinishDeletingSpace(workspace, Guid.NewGuid(), deleting, operation));
        Assert.Equal(3UL, session.Revision);
        var after = StoredParts(directory.File);
        Assert.True(after["core"].AsSpan().SequenceEqual(session.Checkpoint().Read("core")));
        Assert.True(after["journal"].AsSpan().SequenceEqual(sync.Snapshot.Read()));
        var tombstone = JsonNode.Parse(sync.Snapshot.Read())!["records"]!.AsArray().Single(record =>
            record!["id"]!["kind"]!.GetValue<string>() == "space" && JsonNode.DeepEquals(record["spaceID"], second["id"]));
        Assert.Equal("explicitDelete", tombstone!["tombstone"]!["reason"]!.GetValue<string>());
    }

    [Fact]
    public void APrivateWorkspaceStartsFromThePrivateTemplateAndReachesNeitherTheFileNorTheJournal() {
        using var directory = new StorageDirectory();
        var document = SavedSession().Document["session"]!.AsObject();
        document.Remove("disposableSeedMarker");
        Dictionary<string, byte[]> before;
        using (var app = new OdeApp(new AppConfiguration(directory.Path, DevicePlatform.Desktop))) {
            var answered = app.Send(Adoption(document));
            var (_, opened) = TestWorkspaces.OpenStored(app);
            var sync = app.StoredSync!;
            sync.Flush();
            _ = DrainLaunch(app, [.. answered, .. opened]);
            before = StoredParts(directory.File);
            var staged = sync.Snapshot;

            // It opens with the one private Space a private window starts with.
            var workspace = Assert.Single(app.Send(new OpenWorkspace(WorkspaceKind.Private, Seed: null)).OfType<WorkspaceOpened>());
            var space = Assert.Single(workspace.Session.Spaces);
            Assert.Equal(WorkspaceKind.Private, workspace.Kind);
            Assert.Equal(("Private", "eyeglasses", BuiltInSearchProvider.DuckDuckGo, CurrentTabCleanup.Never, false),
                (space.Settings.Name, space.Settings.Symbol, space.Settings.BrowsingPreferences.SelectedBuiltInEngine,
                    space.Settings.BrowsingPreferences.CurrentTabCleanup, space.Settings.CredentialPreferences.IsEnabled));
            Assert.Single(space.Tabs);

            // What it browses stays in memory: nothing is saved or staged.
            var window = Guid.NewGuid();
            app.Send(new OpenWindow(window, workspace.WorkspaceId, Saved: false, null, null, [], RestoresTabs: true));
            app.Send(new OpenTab(workspace.WorkspaceId, window, space.Id, Guid.NewGuid(),
                new TabContent("https://private.example/", null, "Private page"), TabPlacement.Current, null, false));
            app.Send(new SetSpaceIdentity(workspace.WorkspaceId, space.Id, "Renamed in private", "eyeglasses", SpaceAccent.Teal));
            Assert.Null(app.Workspace(workspace.WorkspaceId).Storage);
            Assert.Same(staged, sync.Snapshot);
            Assert.DoesNotContain(app.Drain(), change => change is Saved or SyncJournalChanged);
        }
        // Closing the core saves whatever is still pending, and none of it was private.
        AssertSameParts(before, StoredParts(directory.File));
    }

    [Fact]
    public void AJournalIsNeverWrittenAheadOfTheSessionItWasStagedFrom() {
        using var directory = new StorageDirectory();
        var fixture = SavedSession();
        var document = fixture.Document["session"]!.AsObject();
        var device = Guid.NewGuid();
        var journal = JournalDocument(SyncTabRecord(fixture.Tab, fixture.Space, 9, device));
        using var app = new OdeApp(new AppConfiguration(directory.Path, DevicePlatform.Desktop));
        app.Send(Adoption(document, journal));
        app.Send(Renaming(TestWorkspaces.OpenStored(app).Workspace, document, "Edited before staging"));
        app.Send(new AcknowledgeUploads([new(new(SyncRecordKind.Tab, fixture.Tab), new SyncVersion(9, device))]));

        // Whichever write came first, the journal is on disk with the session it followed.
        var stored = StoredParts(directory.File);
        Assert.True(stored["journal"].AsSpan().SequenceEqual(app.StoredSync!.Snapshot.Read()));
        Assert.Equal("Edited before staging", StoredCore(stored)["spaces"]![0]!["tabs"]![0]!["customTitle"]!.GetValue<string>());
    }

    [Fact]
    public void RecoveryKeepsTheSessionExactlyAsLoadedAndRepairIsTheFirstSave() {
        using var directory = new StorageDirectory();
        var fixture = SavedSession();
        var document = fixture.Document["session"]!.AsObject();
        // A second Space that reuses the first one's profile and tab: repair must
        // give it identities of its own.
        var twin = document["spaces"]![0]!.DeepClone().AsObject();
        twin["id"] = SwiftId(Guid.NewGuid());
        document["spaces"]!.AsArray().Add(twin);
        WriteStoredFile(directory.File, document, JournalDocument(SyncTabRecord(fixture.Tab, fixture.Space, 1, Guid.NewGuid())));
        var written = StoredParts(directory.File);

        using (var app = new OdeApp(new AppConfiguration(directory.Path, DevicePlatform.Desktop))) {
            Assert.True(app.Storage!.HasPendingRecovery);
            AssertSameParts(written, StoredParts(directory.File));
            app.Send(new CompleteLaunchRecovery());
            var deadline = DateTime.UtcNow.AddSeconds(10);
            while (app.Storage.HasPendingRecovery && DateTime.UtcNow < deadline) Thread.Sleep(2);
            Assert.False(app.Storage.HasPendingRecovery);
            AssertSameParts(written, StoredParts(directory.Recovery));
            var (workspace, opened) = TestWorkspaces.OpenStored(app);
            var spaces = app.Workspace(workspace).Current.Spaces;
            Assert.Equal(spaces, Assert.IsType<WorkspaceOpened>(opened.Single(change => change is WorkspaceOpened)).Session.Spaces);
            Assert.NotEqual(spaces[0].ProfileId, spaces[1].ProfileId);
            // The repaired tab wears the image the platform keeps for the tab it came from.
            var repaired = spaces[1].Tabs[0].Id;
            Assert.NotEqual(fixture.Tab, repaired);
            Assert.Equal(new TabCopied(workspace, fixture.Tab, repaired), Assert.Single(opened.OfType<TabCopied>()));
        }

        var saved = StoredCore(StoredParts(directory.File));
        var profiles = saved["spaces"]!.AsArray().Select(space => space!["profile"]!["id"]!.GetValue<string>()).ToArray();
        Assert.Equal(2, profiles.Distinct().Count());
        AssertSameParts(written, StoredParts(directory.Recovery));
    }

    [Fact]
    public void TheDeviceStoreRewritesOnlyThePartsThatDifferFromWhatItLastWrote() {
        using var directory = new StorageDirectory();
        using (new OdeApp(new AppConfiguration(directory.Path, DevicePlatform.Desktop))) { }
        void Write(DeviceRecords records, DeviceRecords? written) {
            using var connection = SqliteConnection.Open(directory.File, Sqlite.OpenReadWrite);
            connection.InTransaction(() => connection.WriteDevice(records, written));
        }
        Guid first = Guid.NewGuid(), second = Guid.NewGuid();
        var held = DeviceRecords.Empty with {
            Reopening = [first],
            SetupCompleted = true,
            DefaultEngine = EngineKind.Chromium,
            ContentBlockingLevel = ContentBlockingLevel.Strict,
            CustomFilters = "||ads.example^"
        };
        Write(held, written: null);
        var stored = StoredDevice(directory.File);
        Assert.Equal([first], stored.Reopening);
        Assert.True(stored.SetupCompleted);
        Assert.Equal(EngineKind.Chromium, stored.DefaultEngine);
        Assert.Equal(ContentBlockingLevel.Strict, stored.ContentBlockingLevel);
        Assert.Equal("||ads.example^", stored.CustomFilters);

        // A part equal to what the caller says it wrote is left as the store holds it.
        var next = held with {
            Reopening = [second],
            SetupCompleted = false,
            DefaultEngine = EngineKind.WebKit,
            ContentBlockingLevel = ContentBlockingLevel.Off,
            CustomFilters = ""
        };
        Write(next, written: next);
        stored = StoredDevice(directory.File);
        Assert.Equal([first], stored.Reopening);
        Assert.True(stored.SetupCompleted);
        Assert.Equal("||ads.example^", stored.CustomFilters);

        // Only the parts that differ from what was written are rewritten.
        Write(next, written: held with { CustomFilters = "", DefaultEngine = EngineKind.WebKit });
        stored = StoredDevice(directory.File);
        Assert.Equal([second], stored.Reopening);
        Assert.False(stored.SetupCompleted);
        Assert.Equal(ContentBlockingLevel.Off, stored.ContentBlockingLevel);
        Assert.Equal(EngineKind.Chromium, stored.DefaultEngine);
        Assert.Equal("||ads.example^", stored.CustomFilters);
    }

    [Fact]
    public void DeviceRecordsSkipASaveOnlyWhenEveryPartIsUnchanged() {
        Guid space = Guid.NewGuid(), id = Guid.NewGuid();
        var site = new SiteOrigin("https", "news.example", 443);
        var memory = PaletteMemory.Starting(DateTimeOffset.UnixEpoch);
        var outcome = new SetupImportOutcome(id, "Source", SetupImportOutcomeStatus.Imported, 1, 1, 0, 0, [], 0, 0, 0, 0, []);
        DeviceRecords Held() => DeviceRecords.Empty with {
            Windows = [new SavedWindow(id, space, [], [], Used: 1)],
            Reopening = [id],
            SiteEngines = [new SiteEngineChoice(space, site, EngineKind.Chromium)],
            DefaultEngine = EngineKind.WebKit,
            SetupCompleted = true,
            Adopted = new HashSet<DeviceAdoption> { DeviceAdoption.WindowRecords },
            TabGroups = [new TabGroupRecord(id, space, EngineKind.Chromium, "Reading", TabGroupColor.Blue)],
            PaletteMemories = new Dictionary<Guid, PaletteMemory> { [space] = memory },
            ImportOutcomes = [outcome],
            ContentBlockingLevel = ContentBlockingLevel.Strict,
            FilterListChoices = new Dictionary<FilterList, bool> { [FilterList.EasyList] = false },
            BlockingSites = [new SiteContentBlocking(space, site)],
            CustomFilterLists = [new CustomFilterList(id, "https://lists.example/filters.txt", IsOn: true)],
            CustomFilters = "||ads.example^"
        };
        var held = Held();

        // Records rebuilt from new collections that hold the same values are equal.
        Assert.True(held.Equals(Held()));
        Assert.False(held.Equals(null));
        // A palette memory counts as unchanged only while it is the same instance.
        Assert.False(held.Equals(held with { PaletteMemories = new Dictionary<Guid, PaletteMemory> { [space] = PaletteMemory.Starting(DateTimeOffset.UnixEpoch) } }));
        DeviceRecords[] changed = [
            held with { Windows = [] },
            held with { Reopening = [] },
            held with { SiteEngines = [] },
            held with { DefaultEngine = null },
            held with { Links = LinkPreferences.Default with { FocusesNewTabs = !LinkPreferences.Default.FocusesNewTabs } },
            held with { SetupDraft = new KeptSetupDraft([], OrderWasEdited: true) },
            held with { SetupCompleted = false },
            held with { Adopted = new HashSet<DeviceAdoption>() },
            held with { TabGroups = [] },
            held with { SearchCatalog = SearchCatalog.Starting(language: "en", region: "US") },
            held with { PaletteMemories = new Dictionary<Guid, PaletteMemory>() },
            held with { Agents = AgentPreferences.Off with { IsOn = true } },
            held with { ImportOutcomes = [] },
            held with { ContentBlockingLevel = ContentBlockingLevel.Off },
            held with { FilterListChoices = new Dictionary<FilterList, bool> { [FilterList.EasyList] = true } },
            held with { FilterListChoices = new Dictionary<FilterList, bool>() },
            held with { BlockingSites = [] },
            held with { CustomFilterLists = [] },
            held with { CustomFilters = "" }
        ];
        Assert.All(changed, records => Assert.False(held.Equals(records)));
    }

    [Fact]
    public void ANewFileOpensWithAnEmptyDeviceStoreThatSaves() {
        using var directory = new StorageDirectory();
        var window = Guid.NewGuid();
        using (var app = new OdeApp(new AppConfiguration(directory.Path, DevicePlatform.Desktop))) {
            Assert.Null(app.Storage!.DeviceUnreadable);
            Assert.Equal(DeviceRecords.Empty, app.Storage.Device);
            app.Send(Adoption(SavedSession().Document["session"]!.AsObject()));
            var (workspace, _) = TestWorkspaces.OpenStored(app);
            SaveWindow(app, workspace, window);
            Assert.DoesNotContain(app.Drain(), change => change is StorageFailed);
        }
        Assert.Contains(window, StoredDevice(directory.File).Windows.Select(record => record.Id));
    }

    [Fact]
    public void ADeviceStoreThatCannotBeReadIsAnnouncedAndKeptUntouchedForTheNextLaunch() {
        using var directory = new StorageDirectory();
        var (first, second, third) = (Guid.NewGuid(), Guid.NewGuid(), Guid.NewGuid());
        using (var app = new OdeApp(new AppConfiguration(directory.Path, DevicePlatform.Desktop))) {
            app.Send(Adoption(SavedSession().Document["session"]!.AsObject()));
            SaveWindow(app, TestWorkspaces.OpenStored(app).Workspace, first);
        }
        var kept = StoredDevice(directory.File);
        Assert.Contains(first, kept.Windows.Select(record => record.Id));

        // The session opens over a store that does not read. The launch is
        // told, keeps no records, and writes none over the ones it never read.
        BreakDeviceStore(directory.File);
        {
            var (app, workspace, announced) = Relaunched(directory);
            using var disposal = app;
            Assert.Contains(new StorageFailed(StorageFailure.Unavailable), announced);
            Assert.Equal(StorageFailure.Unavailable, app.Storage!.DeviceUnreadable);
            Assert.Equal(DeviceRecords.Empty, app.Storage.Device);
            SaveWindow(app, workspace, second);
            Assert.Equal(StorageFailure.Unavailable,
                Assert.Throws<StorageException>(() => app.Storage.SaveDevice(DeviceRecords.Empty)).Reason);
        }
        RepairDeviceStore(directory.File);
        var preserved = StoredDevice(directory.File);
        Assert.Equal(kept.Windows.Select(record => record.Id), preserved.Windows.Select(record => record.Id));
        Assert.Equal((kept.SetupCompleted, kept.Adopted.Count, kept.SitePermissions.Count),
            (preserved.SetupCompleted, preserved.Adopted.Count, preserved.SitePermissions.Count));

        // The next launch reads the store again and saves to it again.
        {
            var (app, workspace, announced) = Relaunched(directory);
            using var disposal = app;
            Assert.DoesNotContain(announced, change => change is StorageFailed);
            Assert.Null(app.Storage!.DeviceUnreadable);
            Assert.Contains(first, app.Storage.Device.Windows.Select(record => record.Id));
            SaveWindow(app, workspace, third);
        }
        Assert.Equal(new[] { first, third }.Order(), StoredDevice(directory.File).Windows.Select(record => record.Id).Order());
    }

    [Fact]
    public void AFileTheCoreMustNotUseIsRefusedWithoutWritingToIt() {
        var document = SavedSession().Document["session"]!.AsObject();
        var journal = JournalDocument(SyncTabRecord(Guid.NewGuid(), Guid.NewGuid(), 1, Guid.NewGuid()));

        using (var newer = new StorageDirectory()) {
            WriteStoredFile(newer.File, document, journal, version: 2);
            var bytes = File.ReadAllBytes(newer.File);
            Assert.IsType<StorageFromNewerApp>(Assert.Throws<Rejected>(() => new OdeApp(new AppConfiguration(newer.Path, DevicePlatform.Desktop))).Rejection);
            Assert.Equal(bytes, File.ReadAllBytes(newer.File));
        }
        using (var newerJournal = new StorageDirectory()) {
            var future = journal.DeepClone().AsObject();
            future["schemaVersion"] = 2;
            WriteStoredFile(newerJournal.File, document, future);
            Assert.IsType<StorageFromNewerApp>(
                Assert.Throws<Rejected>(() => new OdeApp(new AppConfiguration(newerJournal.Path, DevicePlatform.Desktop))).Rejection);
        }
        using (var incomplete = new StorageDirectory()) {
            WriteStoredFile(incomplete.File, document, journal);
            using (var connection = SqliteConnection.Open(incomplete.File, Sqlite.OpenReadWrite))
                connection.Execute("DELETE FROM checkpoint WHERE part LIKE 'history.%'");
            var bytes = File.ReadAllBytes(incomplete.File);
            var refused = Assert.Throws<Rejected>(() => new OdeApp(new AppConfiguration(incomplete.Path, DevicePlatform.Desktop))).Rejection;
            Assert.Equal(new StorageUnreadable(StorageFailure.Damaged), refused);
            Assert.Equal(bytes, File.ReadAllBytes(incomplete.File));
            Assert.False(File.Exists(incomplete.Recovery));
        }
        using (var restoring = new StorageDirectory()) {
            File.WriteAllBytes(restoring.File + ".restore-pending", []);
            Assert.IsType<StorageRestoreInterrupted>(
                Assert.Throws<Rejected>(() => new OdeApp(new AppConfiguration(restoring.Path, DevicePlatform.Desktop))).Rejection);
            Assert.False(File.Exists(restoring.File));
        }
    }

    [Fact]
    public void TheHostIsWokenOnceForChangesTheCoreStartedAndDrainsThemInOrder() {
        using var directory = new StorageDirectory();
        using var memoryOnly = new AppClient();
        Assert.Equal(CoreStatus.Ok, memoryOnly.SettleSync());
        Assert.Equal(new NoStoredSession(), memoryOnly.Refuse(new PendingUploads()));

        using var app = new AppClient(directory.Path);
        Assert.Equal(CoreStatus.Ok, app.SettleSync());
        Assert.Equal(new NoStoredSession(), app.Refuse(new PendingUploads()));
        Assert.Equal(new NoStoredSession(), app.Refuse(new OpenWorkspace(WorkspaceKind.Persistent, Seed: null)));
        Volatile.Write(ref wakes, 0);
        Assert.Equal(CoreStatus.Ok, app.SetWake(&CountWake, 42));
        var adoption = Adoption(SavedSession().Document["session"]!.AsObject());
        // The file now holds a session, which opens as a workspace of its own.
        // Its first save runs behind the intent: a save that lands before the
        // intent answers travels in that answer, and one that lands after
        // wakes the host once for a drain.
        var answer = app.Send(adoption);
        Assert.Equal([typeof(SessionAdopted)], answer.Where(change => change is not Saved).Select(change => change.GetType()));
        if (answer.OfType<Saved>().SingleOrDefault() is { } early) {
            Assert.Equal(new Saved(1), early);
        } else {
            var deadline = DateTime.UtcNow.AddSeconds(10);
            while (Volatile.Read(ref wakes) == 0 && DateTime.UtcNow < deadline) Thread.Sleep(5);
            Assert.Equal(1, Volatile.Read(ref wakes));
            Assert.Equal([new Saved(1)], app.Drain());
        }
        Assert.Empty(app.Drain());
        // The file holds a session now, so a second adoption finds nothing to do.
        Assert.Empty(app.Send(adoption));
        Assert.Equal(CoreStatus.Ok, app.SetWake(null, 0));

        var opened = Assert.Single(app.Send(new OpenWorkspace(WorkspaceKind.Persistent, Seed: null)).OfType<WorkspaceOpened>());
        Assert.Equal(WorkspaceKind.Persistent, opened.Kind);
        Assert.Equal(CoreStatus.Ok, app.SettleSync());
    }

    [Fact]
    public void OpeningAValidStoredSessionReadsEachPartOnce() {
        using var directory = new StorageDirectory();
        var fixture = SavedSession();
        var document = fixture.Document["session"]!.AsObject();
        WriteStoredFile(directory.File, document, JournalDocument(SyncTabRecord(fixture.Tab, fixture.Space, 1, Guid.NewGuid())), version: 1);

        using (var storage = SessionStorage.Open(directory.Path, _ => { }, out var loaded)) {
            Assert.Equal(1, storage.OpenPartReads);
            Assert.NotNull(loaded.Session);
            Assert.NotNull(loaded.Journal);
        }

        // An unversioned file falls back to reading once on the writable connection.
        using var unversioned = new StorageDirectory();
        WriteStoredFile(unversioned.File, document, JournalDocument(SyncTabRecord(fixture.Tab, fixture.Space, 1, Guid.NewGuid())), version: 0);
        using (var storage = SessionStorage.Open(unversioned.Path, _ => { }, out var loaded)) {
            Assert.Equal(1, storage.OpenPartReads);
            Assert.NotNull(loaded.Session);
            Assert.NotNull(loaded.Journal);
        }
    }

    [Fact]
    public void SessionAndHistoryDatabasesSetFourMiBJournalSizeLimit() {
        using var directory = new StorageDirectory();
        using var storage = SessionStorage.Open(directory.Path, _ => { }, out _);
        Assert.Equal("4194304", storage.Pragma("journal_size_limit"));

        using var history = HistoryStore.Open(directory.Path, _ => { });
        Assert.NotNull(history);
        Assert.Equal("4194304", history.Pragma("journal_size_limit"));
    }

    [Fact]
    public void TickingTitleUpdatesCoalesceLongerWhilePendingSaveAndDisposeAlwaysPersistLatestTitle() {
        using var directory = new StorageDirectory();
        var fixture = SavedSession();
        var document = fixture.Document["session"]!.AsObject();
        Guid spaceId = fixture.Space;
        Guid tabId = fixture.Tab;

        using (var app = new OdeApp(new AppConfiguration(directory.Path, DevicePlatform.Desktop))) {
            app.Send(Adoption(document));
            var workspace = TestWorkspaces.OpenStored(app).Workspace;
            var window = Guid.NewGuid();
            app.Send(new OpenWindow(window, workspace, Saved: true, null, spaceId, [], RestoresTabs: true));
            var engine = app.RegisterEngine(new EngineRegistration(EngineKind.WebKit, EngineCapability.Required, IsDefault: true), _ => { });
            var page = Guid.NewGuid();
            app.Send(new OpenPage(page, workspace, spaceId, tabId, window));
            app.Report(engine, new PageCreated(page));
            const string url = "https://example.com/live";
            app.Report(engine, new NavigationStarted(page, url, SameDocument: false));
            app.Report(engine, new NavigationCommitted(page, url, SameDocument: false));
            app.Report(engine, new NavigationFinished(page, url, "Initial"));
            app.EndTurn();
            _ = DrainUntil(app, _ => app.Query(new PendingSave()).Revision is null);

            // Exhaust the 5 initial visit-title updates so subsequent titles have visit == false.
            for (int i = 1; i <= 6; i++) {
                app.Report(engine, new PageStateChanged(page,
                    new PageSnapshot(url, null, $"Warm {i}", false, PageSecurityFacts.Unknown, PageMediaActivity.None)));
                app.Drain();
            }
            _ = DrainUntil(app, _ => app.Query(new PendingSave()).Revision is null);

            // Rapid ticking titles coalesce beyond the normal 500 ms save-behind delay.
            app.Report(engine, new PageStateChanged(page,
                new PageSnapshot(url, null, "Tick A", false, PageSecurityFacts.Unknown, PageMediaActivity.None)));
            app.Report(engine, new PageStateChanged(page,
                new PageSnapshot(url, null, "Tick B", false, PageSecurityFacts.Unknown, PageMediaActivity.None)));
            app.Drain();
            Thread.Sleep(700);
            Assert.NotEqual("Tick B", StoredCore(StoredParts(directory.File))["spaces"]![0]!["tabs"]![0]!["title"]!.GetValue<string>());

            // PendingSave expedites the coalesced title immediately.
            _ = DrainUntil(app, _ => app.Query(new PendingSave()).Revision is null);
            Assert.Equal("Tick B", StoredCore(StoredParts(directory.File))["spaces"]![0]!["tabs"]![0]!["title"]!.GetValue<string>());

            // Dispose flushes the latest coalesced title even without PendingSave.
            app.Report(engine, new PageStateChanged(page,
                new PageSnapshot(url, null, "Final Before Quit", false, PageSecurityFacts.Unknown, PageMediaActivity.None)));
            app.Drain();
        }

        Assert.Equal("Final Before Quit", StoredCore(StoredParts(directory.File))["spaces"]![0]!["tabs"]![0]!["title"]!.GetValue<string>());
    }

    [Fact]
    public void FragmentCachedCheckpointMatchesFullCodecEncodeByteForByte() {
        var now = new DateTimeOffset(2026, 11, 20, 12, 0, 0, TimeSpan.Zero);
        var space1 = new Guid("11111111-1111-1111-1111-111111111111");
        var space2 = new Guid("22222222-2222-2222-2222-222222222222");
        var tab1 = new Guid("aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa");
        var tab2 = new Guid("bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb");
        var tab3 = new Guid("cccccccc-cccc-cccc-cccc-cccccccccccc");
        var folder1 = new Guid("dddddddd-dddd-dddd-dddd-dddddddddddd");
        var split1 = new Guid("eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee");
        var settings1 = new SpaceSettings("Work & <Dev>", "hammer", SpaceAccent.Teal,
            SpaceBranding.Legacy(SpaceAccent.Teal, "hammer") with {
                HasCustomAppearance = true,
                SymbolColor = new BrandColor(0.2, 0.4, 0.6, 1.0)
            },
            StoredSessionCodec.DefaultBrowsingPreferences with { FollowsDefaultSearch = false },
            StoredSessionCodec.DefaultCredentialPreferences,
            SpaceAccessPolicy.Open,
            IsSavedTabsExpanded: true,
            SavedTabsExpansionModifiedAt: now,
            SeparatesPinnedTabs: true,
            SeparatesPinnedTabsModifiedAt: now,
            Boosts: new SpaceBoosts([new SiteBoost("example.com", true, false, 0.1, 0.2, 1.0, 1.1, null, [".ad", "#promo"], "body{}")]));
        var settings2 = new SpaceSettings("Personal", "book", SpaceAccent.Indigo,
            null,
            StoredSessionCodec.DefaultBrowsingPreferences,
            StoredSessionCodec.DefaultCredentialPreferences,
            SpaceAccessPolicy.DeviceOwnerAuthentication,
            IsSavedTabsExpanded: false,
            SavedTabsExpansionModifiedAt: null);
        var stateTab1 = new TabState(tab1, "Title \"1\" <tag>", "https://example.com/?a=1&b=2", null, "https://example.com/", "globe",
            "https://example.com/fav.ico", new TabIconAccent(0.1, 0.2, 0.3), TabIconMode.Automatic, TabPlacement.Pinned, folder1, split1,
            now, now, "Custom Name", now, KeepsPageLoaded: true, ParentTabId: null, CollapsesNestedTabs: true);
        var stateTab2 = new TabState(tab2, "Second", "https://example.org/", null, null, "globe", null, null, null, TabPlacement.Current,
            null, null, now, null, null, null, KeepsPageLoaded: false, ParentTabId: tab1, CollapsesNestedTabs: false);
        var stateTab3 = new TabState(tab3, "Archived", "https://archive.example/", null, null, "globe", null, null, null, TabPlacement.Saved,
            null, null, now, null, null, null, KeepsPageLoaded: false);
        var h1 = new HistoryEntryState(Guid.NewGuid(), "https://example.com/?q=hello+world", "Example \"One\"", now, now, 3);
        var h2 = new HistoryEntryState(Guid.NewGuid(), "https://example.org/", "Org <Two>", now.AddMinutes(-5), now.AddMinutes(-1), 1);

        var session1 = new SessionState(
            [
                new SpaceState(space1, Guid.NewGuid(), settings1,
                    [new FolderState(folder1, TabPlacement.Pinned, "Folder <1>", "folder", new BrandColor(0.5, 0.5, 0.5, 1), null, false, now, tab1)],
                    [stateTab1, stateTab2],
                    [new SplitGroupState(split1, "Split", now, "rectangle.split.2x1", now, new BrandColor(0.1, 0.2, 0.3, 0.8), now)],
                    [new ArchivedTabState(stateTab3, now, ArchiveReason.Closed)],
                    [h1, h2],
                    new SpaceMembership(space2, Guid.NewGuid(), now)),
                new SpaceState(space2, Guid.NewGuid(), settings2, [], [], [], [], [])
            ],
            DefaultSpaceId: space1,
            DisposableSeedMarker: Guid.NewGuid(),
            SpaceDeletions: [new SpaceDeletionState(Guid.NewGuid(), Guid.NewGuid(), Guid.NewGuid(), [Guid.NewGuid()], space2)],
            AppPreferences: AppPreferences.Default with { NestsTabsOpenedFromPages = true });

        static void AssertByteForByte(SessionState s) {
            var checkpoint = new NativeSessionCheckpoint(s);
            var expectedCore = System.Text.Encoding.UTF8.GetBytes(
                StoredSessionCodec.Encode(s with { Spaces = [.. s.Spaces.Select(sp => sp with { History = [] })] }).ToJsonString());
            Assert.True(expectedCore.AsSpan().SequenceEqual(checkpoint.Core()), "Core bytes mismatch");
            foreach (var sp in s.Spaces) {
                var expectedHistory = System.Text.Encoding.UTF8.GetBytes(StoredSessionCodec.EncodeHistory(sp.History).ToJsonString());
                Assert.True(expectedHistory.AsSpan().SequenceEqual(checkpoint.History(sp.Id)), $"History bytes mismatch for {sp.Id}");
            }
        }

        AssertByteForByte(session1);

        // Mutate one tab and prepend one history entry, exercising cached hits on unchanged Spaces/tabs/history.
        var h3 = new HistoryEntryState(Guid.NewGuid(), "https://new.example/", "New & Updated", now.AddMinutes(1), now.AddMinutes(1), 1);
        var mutatedSpace1 = session1.Spaces[0] with {
            Tabs = [stateTab1 with { Title = "Retitled" }, stateTab2],
            History = [h3, h1, h2]
        };
        var session2 = session1.Replacing(mutatedSpace1);
        AssertByteForByte(session2);
    }

    [Fact]
    public void SessionStorageRetainsNoRawPartByteArraysAfterOpenOrWrite() {
        using var directory = new StorageDirectory();
        var fixture = SavedSession();
        var document = fixture.Document["session"]!.AsObject();
        WriteStoredFile(directory.File, document, JournalDocument(SyncTabRecord(fixture.Tab, fixture.Space, 1, Guid.NewGuid())));

        using var storage = SessionStorage.Open(directory.Path, _ => { }, out var loaded);
        Assert.NotNull(loaded.Session);

        // No field on SessionStorage may hold raw byte[] part blobs or Dictionary<string, byte[]>.
        foreach (var field in typeof(SessionStorage).GetFields(System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.NonPublic)) {
            var value = field.GetValue(storage);
            Assert.False(value is byte[], $"Field {field.Name} retained a byte[].");
            Assert.False(value is System.Collections.IDictionary dict
                && dict.Values.Cast<object?>().Any(v => v is byte[]),
                $"Dictionary field {field.Name} retained raw byte[] values.");
        }

        // Save once to canonicalize, then writing the exact same session skips rewriting parts.
        storage.Save(loaded.Session!, 2);
        var canonicalParts = StoredParts(directory.File);
        storage.Save(loaded.Session!, 3);
        AssertSameParts(canonicalParts, StoredParts(directory.File));

        var updatedSpace = loaded.Session!.Spaces[0] with {
            Tabs = [loaded.Session.Spaces[0].Tabs[0] with { Title = "Updated via Digest" }, .. loaded.Session.Spaces[0].Tabs.Skip(1)]
        };
        storage.Save(loaded.Session.Replacing(updatedSpace), 4);
        Assert.Equal("Updated via Digest", StoredCore(StoredParts(directory.File))["spaces"]![0]!["tabs"]![0]!["title"]!.GetValue<string>());
    }
}
