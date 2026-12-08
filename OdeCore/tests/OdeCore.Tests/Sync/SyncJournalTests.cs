using System.Text.Json.Nodes;

using OdeCore.Application;
using OdeCore.Contracts;
using OdeCore.Domain;

using Xunit;

namespace OdeCore.Tests;

public sealed partial class BrowserContractsTests {
    private static JsonObject JournalDocument(JsonObject record, ulong? clock = null) => new() {
        ["schemaVersion"] = 1,
        ["deviceID"] = Guid.NewGuid().ToString().ToUpperInvariant(),
        ["logicalClock"] = clock ?? 1UL,
        ["preferences"] = new JsonObject { ["savedStructure"] = true, ["currentTabs"] = true, ["historyAndArchive"] = true, ["extensionSettings"] = false },
        ["records"] = new JsonArray(record.DeepClone()),
        ["pendingRecordIDs"] = new JsonArray(record["id"]!.DeepClone())
    };
    /// `journal` after staging `payloads`, everything a session holds that
    /// syncs, with no tab archived and no Space being deleted.
    private static NativeSyncJournal Staging(NativeSyncJournal journal, SyncDeletionReason reason, double now, params JsonNode[] payloads) =>
        journal.Stage(new JsonArray([.. payloads.Select(payload => (JsonNode?)payload.DeepClone())]), new Dictionary<Guid, ArchiveReason>(),
            new HashSet<Guid>(), reason, now);

    [Fact]
    public void UUIDLetterCaseDoesNotCreateEditsButCaseChangesInTitlesStillDo() {
        var record = SyncTabRecord(Guid.NewGuid(), Guid.NewGuid(), 1, Guid.NewGuid());
        var payload = record["payload"]!["value"]!;
        payload["title"] = "ABCDEFAB-1234-1234-1234-ABCDEFABCDEF";
        var document = JournalDocument(record);
        var journal = new NativeSyncJournal(Bytes(document));
        var desired = record["payload"]!.DeepClone();
        desired["value"]!["id"]!["rawValue"] = IdForTest(payload["id"]!).ToLowerInvariant();
        desired["value"]!["spaceID"]!["rawValue"] = IdForTest(payload["spaceID"]!).ToLowerInvariant();
        var unchanged = Staging(journal, SyncDeletionReason.Superseded, 100, desired);
        Assert.Equal(1UL, JsonNode.Parse(unchanged.Read())!["logicalClock"]!.GetValue<ulong>());
        desired["value"]!["title"] = payload["title"]!.GetValue<string>().ToLowerInvariant();
        Assert.Equal(2UL, JsonNode.Parse(Staging(unchanged, SyncDeletionReason.Superseded, 100, desired).Read())!["logicalClock"]!.GetValue<ulong>());
        static string IdForTest(JsonNode value) => value["rawValue"]!.GetValue<string>();
    }

    [Fact]
    public void TimestampEncodingDoesNotCreateEditsButDifferentDateValuesStillDo() {
        var record = SyncTabRecord(Guid.NewGuid(), Guid.NewGuid(), 1, Guid.NewGuid());
        record["payload"]!["value"]!["positionModifiedAt"] = JsonNode.Parse("811615335.98");
        var document = JournalDocument(record);
        var journal = new NativeSyncJournal(Bytes(document));
        var desired = record["payload"]!.DeepClone();
        desired["value"]!["positionModifiedAt"] = JsonNode.Parse("811615335.98000002");
        var unchanged = Staging(journal, SyncDeletionReason.Superseded, 100, desired);
        Assert.Equal(1UL, JsonNode.Parse(unchanged.Read())!["logicalClock"]!.GetValue<ulong>());
        desired["value"]!["positionModifiedAt"] = Math.BitIncrement(811615335.98);
        Assert.Equal(2UL, JsonNode.Parse(Staging(unchanged, SyncDeletionReason.Superseded, 100, desired).Read())!["logicalClock"]!.GetValue<ulong>());
    }

    [Fact]
    public void RestagingRetainsAdditiveFieldsWithoutRevivingClearedFieldsOrRemovedMembers() {
        var session = SavedSession().Document["session"]!.AsObject();
        var payload = NativeSyncProjection.Project(session, SyncProjectionPreferences(), [])[0]!.AsObject();
        var groupA = new JsonObject { ["id"] = SwiftId(Guid.NewGuid()), ["customTitle"] = "Clear me", ["futureGroup"] = "a" };
        var groupB = new JsonObject { ["id"] = SwiftId(Guid.NewGuid()), ["futureGroup"] = "b" };
        var removed = new JsonObject { ["id"] = SwiftId(Guid.NewGuid()), ["futureGroup"] = "removed" };
        payload["futureEnvelope"] = new JsonArray(true, "opaque", null);
        payload["value"]!["futureSpace"] = ulong.MaxValue;
        payload["value"]!["branding"] = new JsonObject {
            ["futureBranding"] = "kept",
            ["symbolColor"] = new JsonObject { ["red"] = 1.0 },
            ["crest"] = new JsonObject { ["symbol"] = "lion", ["charge"] = new JsonObject { ["kind"] = "system", ["value"] = "star" }, ["futureCrest"] = 4 }
        };
        payload["value"]!["splitGroups"] = new JsonArray(groupA, groupB, removed);
        var record = new JsonObject {
            ["id"] = new JsonObject { ["kind"] = "space", ["value"] = IdForTest(payload["value"]!["id"]!) },
            ["spaceID"] = payload["value"]!["id"]!.DeepClone(),
            ["payload"] = payload.DeepClone(),
            ["version"] = new JsonObject { ["logicalClock"] = 1UL, ["deviceID"] = Guid.NewGuid().ToString() },
            ["futureRecord"] = "kept"
        };
        var document = JournalDocument(record);
        var journal = new NativeSyncJournal(Bytes(document));
        var desired = payload.DeepClone().AsObject(); desired.Remove("futureEnvelope");
        var value = desired["value"]!.AsObject(); value.Remove("futureSpace"); value["name"] = "Renamed";
        value["branding"] = new JsonObject { ["crest"] = new JsonObject { ["symbol"] = "oak" } };
        value["splitGroups"] = new JsonArray(new JsonObject { ["id"] = groupB["id"]!.DeepClone() }, new JsonObject { ["id"] = groupA["id"]!.DeepClone() });
        var updated = new NativeSyncJournal(Staging(journal, SyncDeletionReason.ExplicitDelete, 100, desired).Read());
        var result = JsonNode.Parse(updated.Read())!["records"]![0]!;
        Assert.Equal("kept", result["futureRecord"]!.GetValue<string>());
        Assert.True(JsonNode.DeepEquals(payload["futureEnvelope"], result["payload"]!["futureEnvelope"]));
        var body = result["payload"]!["value"]!;
        Assert.Equal(ulong.MaxValue, body["futureSpace"]!.GetValue<ulong>());
        Assert.Equal("Renamed", body["name"]!.GetValue<string>());
        Assert.Equal("kept", body["branding"]!["futureBranding"]!.GetValue<string>());
        Assert.Equal(4, body["branding"]!["crest"]!["futureCrest"]!.GetValue<int>());
        Assert.Null(body["branding"]!["symbolColor"]); Assert.Null(body["branding"]!["crest"]!["charge"]);
        Assert.Equal(new[] { "b", "a" }, body["splitGroups"]!.AsArray().Select(g => g!["futureGroup"]!.GetValue<string>()));
        Assert.Null(body["splitGroups"]![1]!["customTitle"]);
        Assert.Equal(2UL, JsonNode.Parse(Staging(updated, SyncDeletionReason.ExplicitDelete, 100, desired).Read())!["logicalClock"]!.GetValue<ulong>());
        var deleted = Staging(updated, SyncDeletionReason.ExplicitDelete, 101);
        Assert.Null(JsonNode.Parse(deleted.Read())!["records"]![0]!["payload"]);
        Assert.Equal("explicitDelete", JsonNode.Parse(deleted.Read())!["records"]![0]!["tombstone"]!["reason"]!.GetValue<string>());
        static string IdForTest(JsonNode value) => value["rawValue"]!.GetValue<string>();
    }

    [Fact]
    public void AdditiveTabFieldsFollowArchiveAndRestore() {
        var tab = SyncTabRecord(Guid.NewGuid(), Guid.NewGuid(), 1, Guid.NewGuid());
        tab["payload"]!["value"]!["futureTab"] = "retained";
        var document = JournalDocument(tab);
        var journal = new NativeSyncJournal(Bytes(document));
        var knownTab = tab["payload"]!["value"]!.DeepClone().AsObject(); knownTab.Remove("futureTab");
        var archive = new JsonObject {
            ["type"] = "archive",
            ["value"] = new JsonObject {
                ["tab"] = knownTab.DeepClone(),
                ["archivedAt"] = 200.0,
                ["reason"] = "closed"
            }
        };
        var archived = Staging(journal, SyncDeletionReason.Superseded, 200, archive);
        var records = JsonNode.Parse(archived.Read())!["records"]!.AsArray();
        var archivedRecord = records.Single(r => r!["id"]!["kind"]!.GetValue<string>() == "archive")!;
        Assert.Equal("retained", archivedRecord["payload"]!["value"]!["tab"]!["futureTab"]!.GetValue<string>());
        // Restore on another client that received only the archive record.
        var restored = Staging(new NativeSyncJournal(Bytes(JournalDocument(archivedRecord.AsObject()))), SyncDeletionReason.Superseded, 200,
            new JsonObject { ["type"] = "tab", ["value"] = knownTab });
        var restoredTab = JsonNode.Parse(restored.Read())!["records"]!.AsArray().Single(r => r!["id"]!["kind"]!.GetValue<string>() == "tab")!;
        Assert.Equal("retained", restoredTab["payload"]!["value"]!["futureTab"]!.GetValue<string>());
    }

    [Fact]
    public void ASyncComponentAttachesToOneStoredWorkspaceOnly() {
        var fixture = SavedSession(); var session = fixture.Document["session"]!;
        var initial = new NativeSyncJournal(Bytes(JournalDocument(SyncTabRecord(fixture.Tab, fixture.Space, 9, Guid.NewGuid()))));
        var sync = new NativeSyncAuthority(initial);
        var owner = TestWorkspaces.Session(session);
        owner.AttachSync(sync);
        owner.AttachSync(sync); // A second window shares this family.
        Assert.Throws<InvalidOperationException>(() => TestWorkspaces.Session(session).AttachSync(sync));
        Assert.Throws<InvalidOperationException>(() => TestWorkspaces.Session(session, WorkspaceKind.Private).AttachSync(new(initial)));
    }

    [Fact]
    public void JournalTransitionFailureKeepsOriginalClockPendingIDsAndRecords() {
        var record = SyncTabRecord(Guid.NewGuid(), Guid.NewGuid(), 1, Guid.NewGuid());
        var document = JournalDocument(record, ulong.MaxValue - 1);
        var journal = new NativeSyncJournal(Bytes(document));
        var before = journal.Read().ToArray();
        var changed = record["payload"]!.DeepClone(); changed["value"]!["title"] = "New title";
        var added = changed.DeepClone(); added["value"]!["id"] = SwiftId(Guid.NewGuid());
        Assert.Equal(BrowserRule.SyncClockExhausted,
            Assert.Throws<BrowserRuleException>(() => Staging(journal, SyncDeletionReason.Superseded, 100, changed, added)).Rule);
        Assert.Equal(before, journal.Read());
    }

    [Fact]
    public void JournalAcknowledgesOnlyExactVersionsAndSnapshotsRemainIndependent() {
        var record = SyncTabRecord(Guid.NewGuid(), Guid.NewGuid(), 9, Guid.NewGuid());
        var document = JournalDocument(record);
        var journal = new NativeSyncJournal(Bytes(document));
        var reference = new SyncRecordReference(SyncRecordKind.Tab, Guid.Parse(record["id"]!["value"]!.GetValue<string>()));
        var device = Guid.Parse(record["version"]!["deviceID"]!.GetValue<string>());
        var stale = journal.Acknowledge([new UploadedRecord(reference, new SyncVersion(8, device))]);
        Assert.Single(JsonNode.Parse(stale.Read())!["pendingRecordIDs"]!.AsArray());
        var accepted = stale.Acknowledge([new UploadedRecord(reference, new SyncVersion(9, device))]);
        Assert.Empty(JsonNode.Parse(accepted.Read())!["pendingRecordIDs"]!.AsArray());
        Assert.Single(JsonNode.Parse(journal.Read())!["pendingRecordIDs"]!.AsArray());
        Assert.Equal(9UL, JsonNode.Parse(accepted.Read())!["logicalClock"]!.GetValue<ulong>());
    }

    /// Two spellings of one record are equivalent: a UUID in either letter
    /// case, a timestamp spelled with float noise, and an explicit null for
    /// a missing field. Anything else that differs is an edit.
    [Fact]
    public void TwoSpellingsOfOneRecordAreEquivalentAndAnEditIsNot() {
        string id = Guid.NewGuid().ToString();
        bool Equivalent(string first, string second) => NativeSyncEvaluator.Equivalent(JsonNode.Parse(first), JsonNode.Parse(second));

        Assert.True(Equivalent($$"""{"id":"{{id}}"}""", $$"""{"id":"{{id.ToUpperInvariant()}}"}"""));
        Assert.True(Equivalent($$"""{"spaceID":["{{id}}"]}""", $$"""{"spaceID":["{{id.ToUpperInvariant()}}"]}"""));
        Assert.True(Equivalent($$"""{"kind":"tab","value":"{{id}}"}""", $$"""{"kind":"tab","value":"{{id.ToUpperInvariant()}}"}"""));
        Assert.True(Equivalent("""{"lastActivatedAt":811615335.98}""", """{"lastActivatedAt":811615335.98000002}"""));
        Assert.True(Equivalent("""{"title":"Docs","folderID":null}""", """{"title":"Docs"}"""));
        Assert.True(Equivalent("""[1,{"a":[2]}]""", """[1,{"a":[2]}]"""));

        Assert.False(Equivalent($$"""{"title":"{{id}}"}""", $$"""{"title":"{{id.ToUpperInvariant()}}"}"""));
        Assert.False(Equivalent($$"""{"value":"{{id}}"}""", $$"""{"value":"{{id.ToUpperInvariant()}}"}"""));
        Assert.False(Equivalent("""{"id":"tab"}""", """{"id":"TAB"}"""));
        Assert.False(Equivalent($$"""{"id":"{{id}}"}""", $$"""{"id":"{{Guid.NewGuid()}}"}"""));
        Assert.False(Equivalent("""{"lastActivatedAt":811615335.98}""", """{"lastActivatedAt":811615335.99}"""));
        Assert.False(Equivalent("""{"lastActivatedAt":1}""", """{"lastActivatedAt":"1"}"""));
        Assert.False(Equivalent("""{"logicalClock":9007199254740993}""", """{"logicalClock":9007199254740992}"""));
        Assert.False(Equivalent("""{"title":"Docs","folderID":"x"}""", """{"title":"Docs"}"""));
        Assert.False(Equivalent("""[1,2]""", """[1,2,3]"""));
        Assert.False(Equivalent("""{"a":1}""", """[1]"""));
    }

    [Fact]
    public void StoredJournalAnswersCountsAndReadLazilyRejectsNewerSchemaAndCatchesUpWhenSyncEnables() {
        var spaceId = Guid.NewGuid();
        var deviceId = Guid.NewGuid();
        var r1 = SyncTabRecord(Guid.NewGuid(), spaceId, 1, deviceId);
        var r2 = SyncTabRecord(Guid.NewGuid(), spaceId, 2, deviceId);
        var r3 = SyncTabRecord(Guid.NewGuid(), spaceId, 3, deviceId);
        var doc = new JsonObject {
            ["schemaVersion"] = 1,
            ["deviceID"] = deviceId.ToString("D").ToUpperInvariant(),
            ["logicalClock"] = 3UL,
            ["preferences"] = new JsonObject { ["savedStructure"] = true, ["currentTabs"] = true, ["historyAndArchive"] = true, ["extensionSettings"] = true },
            ["records"] = new JsonArray(r1, r2, r3),
            ["pendingRecordIDs"] = new JsonArray(r1["id"]!.DeepClone(), r2["id"]!.DeepClone())
        };
        var raw = Bytes(doc);

        var direct = new NativeSyncJournal(raw);
        Assert.False(direct.IsMaterialized);
        Assert.Equal(3, direct.RecordCount);
        Assert.Equal(2, direct.PendingCount);
        Assert.True(raw.AsSpan().SequenceEqual(direct.Read()));
        Assert.False(direct.IsMaterialized);

        var decoded = OdeCore.Application.StoredSession.DecodeJournal(raw);
        Assert.False(decoded.IsMaterialized);
        Assert.Equal(3, decoded.RecordCount);
        Assert.Equal(2, decoded.PendingCount);
        Assert.True(raw.AsSpan().SequenceEqual(decoded.Read()));
        Assert.False(decoded.IsMaterialized);

        var newer = doc.DeepClone().AsObject();
        newer["schemaVersion"] = 2;
        var newerBytes = Bytes(newer);
        Assert.Equal(BrowserRule.VersionMismatch, Assert.Throws<BrowserRuleException>(() => new NativeSyncJournal(newerBytes)).Rule);
        Assert.IsType<StorageFromNewerApp>(Assert.Throws<Rejected>(() => OdeCore.Application.StoredSession.DecodeJournal(newerBytes)).Rejection);

        // With sync off, opening a stored session + journal keeps the journal unmaterialized
        // across edits and catches up completely once sync is turned on.
        using var directory = new StorageDirectory();
        var fixture = SavedSession();
        var session = fixture.Document["session"]!.AsObject();
        session.Remove("disposableSeedMarker");
        var storedJournal = JournalDocument(SyncTabRecord(fixture.Tab, fixture.Space, 1, deviceId));
        WriteStoredFile(directory.File, session, storedJournal);

        using var app = new OdeApp(new AppConfiguration(directory.Path, DevicePlatform.Desktop));
        app.Send(new ConfigureCloudSync(IsEnabled: false, CanReachCloud: false));
        var workspace = TestWorkspaces.OpenStored(app).Workspace;
        var window = Guid.NewGuid();
        var openedSpace = SpaceId(session["spaces"]![0]!);
        app.Send(new OpenWindow(window, workspace, Saved: true, null, openedSpace, [], RestoresTabs: true));
        Assert.False(app.StoredSync!.Snapshot.IsMaterialized);

        var addedTab = Guid.NewGuid();
        app.Send(new OpenTab(workspace, window, openedSpace, addedTab, new TabContent("https://example.com/lazy-catchup", null, null),
            TabPlacement.Current, null, Shows: true));
        app.EndTurn();
        app.SettleSync();
        while (app.Query(new PendingSave()).Revision is not null) Thread.Sleep(2);
        Assert.False(app.StoredSync!.Snapshot.IsMaterialized);

        app.Send(new ConfigureCloudSync(IsEnabled: true, CanReachCloud: true, HasEntitlement: true));
        app.EndTurn();
        app.SettleSync();
        _ = DrainUntil(app, changes => changes.OfType<SyncJournalChanged>().Any());
        Assert.True(app.StoredSync!.Snapshot.IsMaterialized);
        var records = JsonNode.Parse(app.StoredSync!.Snapshot.Read())!["records"]!.AsArray();
        Assert.Contains(records, r => Guid.Parse(r!["id"]!["value"]!.GetValue<string>()) == addedTab);
    }

    [Fact]
    public void StagingATypedSessionMatchesFullJsonStagingAcrossHistoryAndTabChanges() {
        var f = new OrderSpace();
        var first = StoredSessionCodec.DecodeSession(f.Session);
        var visit1 = new HistoryEntryState(Guid.NewGuid(), "https://order.example/one", "One",
            DateTimeOffset.FromUnixTimeSeconds(1_700_000_000), DateTimeOffset.FromUnixTimeSeconds(1_700_000_100), 1);
        var visit2 = new HistoryEntryState(Guid.NewGuid(), "https://order.example/two", "Two",
            DateTimeOffset.FromUnixTimeSeconds(1_700_000_200), DateTimeOffset.FromUnixTimeSeconds(1_700_000_300), 2);
        var s0 = first with {
            Spaces = [
                first.Spaces[0] with { History = [visit1] },
                first.Spaces[1] with { History = [visit2] },
                .. first.Spaces.Skip(2)
            ]
        };
        var deviceId = Guid.NewGuid();
        var typed = NativeSyncJournal.Fresh(deviceId).Stage(s0, SyncDeletionReason.Retention, 100);
        var full = NativeSyncJournal.Fresh(deviceId).Stage(StoredSessionCodec.Encode(s0), SyncDeletionReason.Retention, 100);
        Assert.Equal(full.Read(), typed.Read());

        // Tab edit with unchanged per-Space history lists reuses cached history records identically.
        var renamedTab = s0.Spaces[0].Tabs[0] with { Title = "Moved" };
        var s1 = s0 with {
            Spaces = [
                s0.Spaces[0] with { Tabs = [renamedTab, .. s0.Spaces[0].Tabs.Skip(1)] },
                .. s0.Spaces.Skip(1)
            ]
        };
        typed = typed.Stage(s1, SyncDeletionReason.Superseded, 200);
        full = full.Stage(StoredSessionCodec.Encode(s1), SyncDeletionReason.Superseded, 200);
        Assert.Equal(full.Read(), typed.Read());

        // History edit in Space 0 while Space 1's history list stays shared.
        var visit3 = new HistoryEntryState(Guid.NewGuid(), "https://order.example/three", "Three",
            DateTimeOffset.FromUnixTimeSeconds(1_700_000_400), DateTimeOffset.FromUnixTimeSeconds(1_700_000_500), 1);
        var s2 = s1 with {
            Spaces = [
                s1.Spaces[0] with { History = [visit1, visit3] },
                .. s1.Spaces.Skip(1)
            ]
        };
        typed = typed.Stage(s2, SyncDeletionReason.Superseded, 300);
        full = full.Stage(StoredSessionCodec.Encode(s2), SyncDeletionReason.Superseded, 300);
        Assert.Equal(full.Read(), typed.Read());

        // Clearing Space 1's history tombstones its history record identically.
        var s3 = s2 with {
            Spaces = [
                s2.Spaces[0],
                s2.Spaces[1] with { History = [] },
                .. s2.Spaces.Skip(2)
            ]
        };
        typed = typed.Stage(s3, SyncDeletionReason.ExplicitDelete, 400);
        full = full.Stage(StoredSessionCodec.Encode(s3), SyncDeletionReason.ExplicitDelete, 400);
        Assert.Equal(full.Read(), typed.Read());
    }
}
