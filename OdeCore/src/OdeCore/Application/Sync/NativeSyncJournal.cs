using System.Buffers;
using System.Runtime.CompilerServices;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

using OdeCore.Contracts;
using OdeCore.Domain;

namespace OdeCore.Application;

/// Immutable sync state. Copies share records until a semantic transition
/// replaces them; failed transitions never publish clocks, records or pending IDs.
public sealed class NativeSyncJournal {
    #region Types

    private sealed class ParsedJournal(JsonObject metadata, Dictionary<string, JsonObject> records, HashSet<string> pending) {
        public JsonObject Metadata { get; } = metadata;
        public Dictionary<string, JsonObject> Records { get; } = records;
        public HashSet<string> Pending { get; } = pending;
    }

    #endregion

    #region Variables

    public const int MaximumBytes = 64 * 1024 * 1024;
    public const int MaximumRecords = 250_000;
    private static readonly ConditionalWeakTable<JsonObject, byte[]> EncodedRecords = new();
    private static readonly HashSet<string> EmptyRecordNames = new(StringComparer.Ordinal);
    private readonly byte[]? rawBytes;
    private readonly int lazyRecordCount;
    private readonly int lazyPendingCount;
    private readonly Lazy<ParsedJournal> parsed;
    private readonly StagedHistorySnapshot? stagedHistory;
    private ParsedJournal Materialized => parsed.Value;
    internal bool IsMaterialized => parsed.IsValueCreated;
    internal IEnumerable<JsonObject> Records => Materialized.Records.Values;
    internal JsonNode Preferences => Materialized.Metadata["preferences"]!.DeepClone();
    /// How many records wait to upload.
    internal int PendingCount => parsed.IsValueCreated ? parsed.Value.Pending.Count : lazyPendingCount;
    /// How many records the journal holds, tombstones included.
    internal int RecordCount => parsed.IsValueCreated ? parsed.Value.Records.Count : lazyRecordCount;

    #endregion

    #region Constructors

    public NativeSyncJournal(ReadOnlySpan<byte> bytes)
        : this(FromBytes(bytes)) { }

    private NativeSyncJournal(NativeSyncJournal other) {
        rawBytes = other.rawBytes;
        lazyRecordCount = other.lazyRecordCount;
        lazyPendingCount = other.lazyPendingCount;
        parsed = other.parsed;
        stagedHistory = other.stagedHistory;
    }

    private NativeSyncJournal(byte[] rawBytes, int recordCount, int pendingCount) {
        this.rawBytes = rawBytes;
        lazyRecordCount = recordCount;
        lazyPendingCount = pendingCount;
        parsed = new(() => ParseFull(this.rawBytes), LazyThreadSafetyMode.ExecutionAndPublication);
    }

    /// The journal `source`, a stored journal parsed once, which it takes
    /// over: nothing else may hold it.
    internal NativeSyncJournal(JsonObject source) : this(ParseObject(source)) { }

    private NativeSyncJournal(ParsedJournal alreadyParsed, StagedHistorySnapshot? stagedHistory = null) {
        parsed = new(alreadyParsed);
        this.stagedHistory = stagedHistory;
    }

    private NativeSyncJournal(JsonObject metadata, Dictionary<string, JsonObject> records, HashSet<string> pending,
        StagedHistorySnapshot? stagedHistory = null)
        : this(new ParsedJournal(metadata, records, pending), stagedHistory) { }

    /// The journal of a device that has staged nothing yet: no records, the
    /// clock at zero, and every record category synced.
    public static NativeSyncJournal Fresh(Guid deviceId) => new(Encoding.UTF8.GetBytes(new JsonObject {
        ["schemaVersion"] = 1,
        ["deviceID"] = deviceId.ToString("D").ToUpperInvariant(),
        ["logicalClock"] = 0,
        ["preferences"] = new JsonObject {
            ["savedStructure"] = true,
            ["currentTabs"] = true,
            ["historyAndArchive"] = true,
            ["extensionSettings"] = true
        },
        ["records"] = new JsonArray(),
        ["pendingRecordIDs"] = new JsonArray()
    }.ToJsonString()));

    #endregion

    #region Actions - Decoding

    private static NativeSyncJournal FromBytes(ReadOnlySpan<byte> bytes) {
        ValidateStored(bytes, out int schemaVersion, out int recordCount, out int pendingCount);
        if (schemaVersion != 1) throw new BrowserRuleException(BrowserRule.VersionMismatch);
        return new(bytes.ToArray(), recordCount, pendingCount);
    }

    /// Validates top-level JSON structure, `schemaVersion`, `deviceID`,
    /// `logicalClock`, `preferences`, `records` and `pendingRecordIDs` using
    /// a zero-allocation reader, returning `schemaVersion` and record counts
    /// without materializing the `JsonObject` DOM.
    private readonly record struct StoredJournalHeader {
        public int SchemaVersion { get; init; }
        public int RecordCount { get; init; }
        public int PendingCount { get; init; }
        public bool HasSchemaVersion { get; init; }
        public bool HasDeviceId { get; init; }
        public bool HasLogicalClock { get; init; }
        public bool HasPreferences { get; init; }
        public bool HasRecords { get; init; }
        public bool HasPending { get; init; }
    }

    internal static void ValidateStored(ReadOnlySpan<byte> bytes, out int schemaVersion, out int recordCount, out int pendingCount) {
        if (bytes.Length is 0 or > MaximumBytes) throw new BrowserRuleException(BrowserRule.SyncSizeLimit);
        var reader = new Utf8JsonReader(bytes, new JsonReaderOptions { MaxDepth = 64 });
        if (!reader.Read() || reader.TokenType != JsonTokenType.StartObject)
            throw new JsonException("Sync journal must be a JSON object.");
        var header = new StoredJournalHeader();
        while (reader.Read() && reader.TokenType != JsonTokenType.EndObject)
            header = ReadStoredProperty(ref reader, header);
        if (reader.Read()) throw new JsonException("Trailing tokens after sync journal.");
        RequireStoredHeader(header);
        (schemaVersion, recordCount, pendingCount) = (header.SchemaVersion, header.RecordCount, header.PendingCount);
    }

    private static StoredJournalHeader ReadStoredProperty(ref Utf8JsonReader reader, StoredJournalHeader header) {
        if (reader.TokenType != JsonTokenType.PropertyName) throw new JsonException("Expected property name.");
        string property = reader.GetString()!;
        if (!reader.Read()) throw new JsonException("Unexpected end of journal.");
        switch (property) {
            case "schemaVersion":
                return header with { SchemaVersion = ReadRequiredSchemaVersion(ref reader, out _), HasSchemaVersion = true };
            case "deviceID":
                ValidateIdentity(ref reader);
                return header with { HasDeviceId = true };
            case "logicalClock":
                ValidateLogicalClock(ref reader, out _);
                return header with { HasLogicalClock = true };
            case "preferences":
                if (reader.TokenType != JsonTokenType.StartObject)
                    throw new InvalidOperationException("Sync preferences must be an object.");
                reader.Skip();
                return header with { HasPreferences = true };
            case "records":
                return header with { RecordCount = CountRecords(ref reader, out _), HasRecords = true };
            case "pendingRecordIDs":
                return header with { PendingCount = CountArrayItems(ref reader, out _), HasPending = true };
            default:
                reader.Skip();
                return header;
        }
    }

    private static void RequireStoredHeader(StoredJournalHeader header) {
        if (!header.HasSchemaVersion) throw new KeyNotFoundException("Missing schemaVersion.");
        if (header.SchemaVersion > 1) return;
        if (!header.HasDeviceId || !header.HasLogicalClock || !header.HasPreferences || !header.HasRecords || !header.HasPending)
            throw new KeyNotFoundException("Missing required sync journal fields.");
    }

    private static int ReadRequiredSchemaVersion(ref Utf8JsonReader reader, out bool seen) {
        if (reader.TokenType != JsonTokenType.Number || !TryReadInt(ref reader, out int value))
            throw new InvalidOperationException("Invalid schemaVersion.");
        seen = true;
        return value;
    }

    private static void ValidateLogicalClock(ref Utf8JsonReader reader, out bool seen) {
        if (reader.TokenType != JsonTokenType.Number || !TryReadULong(ref reader))
            throw new InvalidOperationException("Invalid logicalClock.");
        seen = true;
    }

    private static int CountRecords(ref Utf8JsonReader reader, out bool seen) {
        if (reader.TokenType != JsonTokenType.StartArray)
            throw new InvalidOperationException("Sync records must be an array.");
        int count = 0;
        while (reader.Read() && reader.TokenType != JsonTokenType.EndArray) {
            count++;
            if (count > MaximumRecords) throw new BrowserRuleException(BrowserRule.SyncRecordLimit);
            if (reader.TokenType != JsonTokenType.StartObject)
                throw new InvalidOperationException("Sync record must be an object.");
            reader.Skip();
        }
        seen = true;
        return count;
    }

    private static int CountArrayItems(ref Utf8JsonReader reader, out bool seen) {
        if (reader.TokenType != JsonTokenType.StartArray)
            throw new InvalidOperationException("Sync pendingRecordIDs must be an array.");
        int count = 0;
        while (reader.Read() && reader.TokenType != JsonTokenType.EndArray) {
            count++;
            reader.Skip();
        }
        seen = true;
        return count;
    }

    internal static NativeSyncJournal FromValidated(byte[] rawBytes, int recordCount, int pendingCount) =>
        new(rawBytes, recordCount, pendingCount);

    internal void EnsureMaterialized() => _ = parsed.Value;

    private static ParsedJournal ParseFull(byte[] bytes) =>
        ParseObject(JsonNode.Parse(bytes, documentOptions: new() { MaxDepth = 64 })!.AsObject());

    private static ParsedJournal ParseObject(JsonObject source) {
        if (SyncJson.Int(source["schemaVersion"]!) != 1) throw new BrowserRuleException(BrowserRule.VersionMismatch);
        // Every member but the records, which the journal keeps by name.
        var metadata = new JsonObject(source.Where(member => member.Key is not ("records" or "pendingRecordIDs"))
            .Select(member => KeyValuePair.Create(member.Key, member.Value?.DeepClone())));
        _ = Id(metadata["deviceID"]);
        var records = RecordMap(source["records"]!.AsArray());
        var pending = source["pendingRecordIDs"]!.AsArray().Select(n => SyncJournalRecord.NameOf(n!)).ToHashSet(StringComparer.Ordinal);
        if (!pending.IsSubsetOf(records.Keys)) throw new BrowserRuleException(BrowserRule.InvalidSyncPending);
        ulong clock = SyncJson.ULong(metadata["logicalClock"]!);
        foreach (var record in records.Values) clock = Math.Max(clock, new SyncJournalRecord(record).Clock);
        metadata["logicalClock"] = clock;
        return new(metadata, records, pending);
    }

    private static bool TryReadInt(ref Utf8JsonReader reader, out int value) {
        if (reader.TryGetInt32(out value)) return true;
        if (reader.TryGetDouble(out double d) && double.IsFinite(d) && d == Math.Floor(d) && d is >= int.MinValue and <= int.MaxValue) {
            value = (int)d;
            return true;
        }
        return false;
    }

    private static bool TryReadULong(ref Utf8JsonReader reader) {
        if (reader.TryGetUInt64(out _)) return true;
        if (reader.TryGetDouble(out double d) && double.IsFinite(d) && d == Math.Floor(d) && d >= 0 && d <= ulong.MaxValue) return true;
        return false;
    }

    private static void ValidateIdentity(ref Utf8JsonReader reader) {
        if (reader.TokenType == JsonTokenType.String) {
            if (!Guid.TryParse(reader.GetString(), out var id) || id == Guid.Empty)
                throw new BrowserRuleException(BrowserRule.InvalidIdentity);
            return;
        }
        if (reader.TokenType != JsonTokenType.StartObject) throw new InvalidOperationException("Invalid deviceID.");
        string? rawValue = null;
        while (reader.Read() && reader.TokenType != JsonTokenType.EndObject) {
            if (reader.TokenType != JsonTokenType.PropertyName) throw new InvalidOperationException("Invalid deviceID.");
            string key = reader.GetString()!;
            if (!reader.Read()) throw new InvalidOperationException("Invalid deviceID.");
            if (key == StoredSessionCodec.Key.RawValue) {
                rawValue = reader.TokenType == JsonTokenType.String ? reader.GetString() : throw new InvalidOperationException("Invalid deviceID.");
            } else {
                reader.Skip();
            }
        }
        if (!Guid.TryParse(rawValue, out var wrappedId) || wrappedId == Guid.Empty)
            throw new BrowserRuleException(BrowserRule.InvalidIdentity);
    }

    private static Guid Id(JsonNode? node) => SyncJson.Identity(node);

    /// An archive reason this build does not know counts as a close, as the
    /// stored session reads it.
    private static ArchiveReason Known(string name) => ArchiveReason.Named(name) ?? ArchiveReason.Closed;

    private static JsonNode PayloadSpace(JsonObject payload) =>
        SyncPayloadType.Of(payload).SpaceIdentity(SyncPayload.ValueOf(payload));

    #endregion

    #region Actions - Journal updates

    /// The journal of a restored checkpoint, owned by a new device identity so
    /// it never reissues a version it issued after the checkpoint was taken.
    /// Its records, clock and pending uploads are unchanged.
    public NativeSyncJournal Recovered(Guid deviceId) {
        var state = Materialized;
        if (deviceId == Id(state.Metadata["deviceID"])) throw new ArgumentException("A recovered journal takes a new device identity.", nameof(deviceId));
        var fields = state.Metadata.DeepClone().AsObject();
        fields["deviceID"] = deviceId.ToString("D").ToUpperInvariant();
        return new(fields, new(state.Records, StringComparer.Ordinal), new(state.Pending, StringComparer.Ordinal));
    }

    /// The Space the record `name` names belongs to here, or null when the
    /// journal holds no such record.
    internal Guid? SpaceOf(string name) => Materialized.Records.TryGetValue(name, out var record) ? new SyncJournalRecord(record).SpaceId : null;

    /// The journal after staging `session`, a typed session whose unchanged
    /// per-Space history lists reuse the history records already staged when
    /// sync preferences and Space cleanup allow it.
    internal NativeSyncJournal Stage(SessionState session, SyncDeletionReason reason, double now,
        IReadOnlyDictionary<string, SyncDeletionReason>? removals = null) {
        var state = Materialized;
        var preferences = state.Metadata["preferences"]!;
        var policy = NativeSyncProjection.Preferences(preferences);
        var cleaning = session.SpaceDeletions.Select(deletion => deletion.SpaceId).ToHashSet();
        bool duplicateSpaces = HasDuplicateSpaces(session.Spaces);
        var (reusedSpaces, preservedHistory) = FindReusableHistory(session.Spaces, cleaning, duplicateSpaces, policy.HistoryAndArchive);
        var projectedSession = ProjectableSession(session, policy.HistoryAndArchive, reusedSpaces);
        var encodedSession = StoredSessionCodec.Encode(projectedSession);
        var payloads = NativeSyncProjection.Project(encodedSession, preferences, state.Records.Values);
        var result = StageCore(payloads, ArchiveReasons(encodedSession), cleaning, reason, now, removals, preservedHistory, out var desired);
        if (duplicateSpaces) return result;
        var nextSpaces = BuildStagedHistory(session.Spaces, cleaning, reusedSpaces, desired, policy.HistoryAndArchive);
        return result.WithStagedHistory(new(policy.HistoryAndArchive, nextSpaces));
    }

    private static bool HasDuplicateSpaces(IReadOnlyList<SpaceState> spaces) {
        var seen = new HashSet<Guid>();
        foreach (var space in spaces)
            if (!seen.Add(space.Id)) return true;
        return false;
    }

    private (HashSet<Guid>? ReusedSpaces, HashSet<string>? PreservedHistory) FindReusableHistory(
        IReadOnlyList<SpaceState> spaces, HashSet<Guid> cleaning, bool duplicateSpaces, bool syncedHistory) {
        if (duplicateSpaces || stagedHistory is not { } prior || prior.SyncedHistoryAndArchive != syncedHistory)
            return (null, null);
        HashSet<Guid>? reusedSpaces = null;
        HashSet<string>? preservedHistory = null;
        foreach (var space in spaces) {
            if (cleaning.Contains(space.Id)) continue;
            if (!prior.Spaces.TryGetValue(space.Id, out var cached) || !ReferenceEquals(cached.Entries, space.History)) continue;
            reusedSpaces ??= [];
            reusedSpaces.Add(space.Id);
            if (cached.RecordNames.Count > 0) {
                preservedHistory ??= new(StringComparer.Ordinal);
                preservedHistory.UnionWith(cached.RecordNames);
            }
        }
        return (reusedSpaces, preservedHistory);
    }

    private static SessionState ProjectableSession(SessionState session, bool syncedHistory, HashSet<Guid>? reusedSpaces) =>
        !syncedHistory || reusedSpaces is { Count: > 0 }
            ? session with {
                Spaces = [.. session.Spaces.Select(space =>
                    !syncedHistory || reusedSpaces?.Contains(space.Id) == true
                        ? space with { History = [] }
                        : space)]
            }
            : session;

    private static Dictionary<Guid, ArchiveReason> ArchiveReasons(JsonObject encodedSession) =>
        NativeSyncProjection.Items(encodedSession, StoredSessionCodec.Key.Spaces)
            .SelectMany(space => NativeSyncProjection.Items(space!, StoredSessionCodec.Key.ArchivedTabs))
            .ToDictionary(archived => Id(archived![StoredSessionCodec.Key.Tab]![StoredSessionCodec.Key.Id]),
                archived => Known(NativeSyncProjection.ArchiveReasonName(archived!)));

    private Dictionary<Guid, (IReadOnlyList<HistoryEntryState> Entries, HashSet<string> RecordNames)> BuildStagedHistory(
        IReadOnlyList<SpaceState> spaces, HashSet<Guid> cleaning, HashSet<Guid>? reusedSpaces,
        Dictionary<string, JsonObject> desired, bool syncedHistory) {
        var projectedHistory = syncedHistory ? CollectProjectedHistory(desired) : null;
        var nextSpaces = new Dictionary<Guid, (IReadOnlyList<HistoryEntryState> Entries, HashSet<string> RecordNames)>();
        foreach (var space in spaces) {
            if (cleaning.Contains(space.Id)) continue;
            if (reusedSpaces?.Contains(space.Id) == true) nextSpaces[space.Id] = stagedHistory!.Spaces[space.Id];
            else if (!syncedHistory) nextSpaces[space.Id] = (space.History, EmptyRecordNames);
            else nextSpaces[space.Id] = (space.History, projectedHistory?.GetValueOrDefault(space.Id) ?? EmptyRecordNames);
        }
        return nextSpaces;
    }

    private static Dictionary<Guid, HashSet<string>>? CollectProjectedHistory(Dictionary<string, JsonObject> desired) {
        Dictionary<Guid, HashSet<string>>? projectedHistory = null;
        foreach (var (name, payload) in desired) {
            if (SyncPayloadType.Of(payload) != SyncPayloadType.History) continue;
            var spaceId = Id(PayloadSpace(payload));
            projectedHistory ??= [];
            if (!projectedHistory.TryGetValue(spaceId, out var names)) {
                names = new(StringComparer.Ordinal);
                projectedHistory[spaceId] = names;
            }
            names.Add(name);
        }
        return projectedHistory;
    }

    /// The journal after staging `session`, a whole session in the stored
    /// format that nothing else holds, under this journal's preferences.
    /// Records it no longer holds are deleted, where their absence authorizes a
    /// deletion, for the reason `removals` names for them by record name, else
    /// for `reason`; `now` in seconds since 2001 dates the tombstones.
    internal NativeSyncJournal Stage(JsonObject session, SyncDeletionReason reason, double now,
        IReadOnlyDictionary<string, SyncDeletionReason>? removals = null) {
        var state = Materialized;
        var archiveReasons = NativeSyncProjection.Items(session, StoredSessionCodec.Key.Spaces)
            .SelectMany(space => NativeSyncProjection.Items(space!, StoredSessionCodec.Key.ArchivedTabs))
            .ToDictionary(archived => Id(archived![StoredSessionCodec.Key.Tab]![StoredSessionCodec.Key.Id]),
                archived => Known(NativeSyncProjection.ArchiveReasonName(archived!)));
        return Stage(NativeSyncProjection.Project(session, state.Metadata["preferences"]!, state.Records.Values), archiveReasons,
            Cleaning(session), reason, now, removals);
    }

    /// The journal after staging `payloads`, everything a session holds that
    /// syncs, as `Stage(session:)` does: `archiveReasons` says why each archived
    /// tab was archived, and a record of a Space in `cleaning`, whose deletion
    /// is under way on this device, is left as it is.
    internal NativeSyncJournal Stage(JsonArray payloads, IReadOnlyDictionary<Guid, ArchiveReason> archiveReasons,
        IReadOnlySet<Guid> cleaning, SyncDeletionReason reason, double now, IReadOnlyDictionary<string, SyncDeletionReason>? removals = null) =>
        StageCore(payloads, archiveReasons, cleaning, reason, now, removals, preservedHistory: null, out _);

    private NativeSyncJournal StageCore(JsonArray payloads, IReadOnlyDictionary<Guid, ArchiveReason> archiveReasons,
        IReadOnlySet<Guid> cleaning, SyncDeletionReason reason, double now, IReadOnlyDictionary<string, SyncDeletionReason>? removals,
        HashSet<string>? preservedHistory, out Dictionary<string, JsonObject> desired) {
        var state = Materialized;
        var preferences = state.Metadata["preferences"]!;
        var draft = new Draft(this);
        desired = draft.Desired(payloads, cleaning, preservedHistory);
        foreach (var (name, payload) in desired.OrderBy(p => p.Key, StringComparer.Ordinal)) {
            if (draft.Records.TryGetValue(name, out var existing)
                && NativeSyncEvaluator.Equivalent(new SyncJournalRecord(existing).Payload, payload)) continue;
            draft.Records[name] = draft.Save(payload);
            draft.Pending.Add(name);
        }
        StageDeletions(draft, state.Records.Values, desired, archiveReasons, cleaning, preferences, reason, now, removals, preservedHistory);
        return draft.Finish();
    }

    private static void StageDeletions(Draft draft, IEnumerable<JsonObject> existingRecords,
        Dictionary<string, JsonObject> desired, IReadOnlyDictionary<Guid, ArchiveReason> archiveReasons, IReadOnlySet<Guid> cleaning,
        JsonNode preferences, SyncDeletionReason reason, double now, IReadOnlyDictionary<string, SyncDeletionReason>? removals,
        HashSet<string>? preservedHistory) {
        HashSet<Guid>? spaces = null;
        Dictionary<Guid, SyncJournalRecord>? folders = null;
        foreach (var (name, json) in draft.Records.ToArray()) {
            if (desired.ContainsKey(name) || preservedHistory?.Contains(name) == true) continue;
            var record = new SyncJournalRecord(json);
            if (cleaning.Contains(record.SpaceId) || record.Payload is not { } payload) continue;
            var deletion = DeletionForRecord(name, record, payload, existingRecords, desired, archiveReasons, preferences, reason,
                removals, ref spaces, ref folders);
            if (deletion is null) continue;
            draft.Records[name] = draft.Delete(json, deletion, now);
            draft.Pending.Add(name);
        }
    }

    private static SyncDeletionReason? DeletionForRecord(string name, SyncJournalRecord record, JsonObject payload,
        IEnumerable<JsonObject> existingRecords, Dictionary<string, JsonObject> desired,
        IReadOnlyDictionary<Guid, ArchiveReason> archiveReasons, JsonNode preferences, SyncDeletionReason reason,
        IReadOnlyDictionary<string, SyncDeletionReason>? removals,
        ref HashSet<Guid>? spaces, ref Dictionary<Guid, SyncJournalRecord>? folders) {
        var type = SyncPayloadType.Of(payload);
        var value = SyncPayload.ValueOf(payload);
        if (!type.SyncsUnder(preferences, value)) return null;
        if (!type.IsPortable(value)) return SyncDeletionReason.Superseded;
        if (spaces is null) {
            var accepted = existingRecords.Select(r => new SyncJournalRecord(r)).ToArray();
            spaces = accepted.Where(r => r.KindName == SyncRecordKind.Space.Name).Select(r => r.SpaceId).ToHashSet();
            folders = accepted.Where(r => r.KindName == SyncRecordKind.Folder.Name).ToDictionary(r => r.Id);
        }
        if (!spaces.Contains(record.SpaceId) || !AncestryArrived(type.ParentFolder(value), folders!)) return null;
        return type.DeletionReason(value, archiveReasons.GetValueOrDefault(record.Id),
            desired.ContainsKey(SyncRecordKind.Space.RecordName(record.SpaceId)), removals?.GetValueOrDefault(name) ?? reason);
    }

    private NativeSyncJournal WithStagedHistory(StagedHistorySnapshot snapshot) =>
        new(Materialized, snapshot);

    /// The journal after merging `incoming`, records in the journal's form:
    /// a record it lacks is taken, and one it holds resolves with the local
    /// copy. A resolution that is neither side's waits to upload.
    internal NativeSyncJournal Merge(JsonArray incoming) {
        if (incoming.Count == 0) return this;
        var draft = new Draft(this);
        foreach (var (name, remote) in draft.Arrive(incoming)) {
            if (!draft.Records.TryGetValue(name, out var local)) {
                draft.Records[name] = remote;
                continue;
            }
            var resolved = NativeSyncEvaluator.Resolve(local, remote);
            draft.Records[name] = resolved;
            // An acknowledged local winner does not become pending merely
            // because a fetch races an older server version.
            if (!NativeSyncEvaluator.Equivalent(resolved, local) && !NativeSyncEvaluator.Equivalent(resolved, remote)) draft.Pending.Add(name);
        }
        return draft.Finish();
    }

    /// The journal that holds exactly `incoming`, records in the journal's
    /// form, with nothing waiting to upload.
    internal NativeSyncJournal Replace(JsonArray incoming) {
        var draft = new Draft(this);
        draft.Records = draft.Arrive(incoming);
        draft.Pending.Clear();
        return draft.Finish();
    }

    /// The journal after rebasing above `cloud`, records the cloud holds, from
    /// `session`, a whole session in the stored format that nothing else holds:
    /// each record is written above the cloud's and waits to upload. A record
    /// the session no longer holds is deleted for the reason `removals` names
    /// for it, else as superseded; `now` in seconds since 2001 dates the
    /// tombstones.
    internal NativeSyncJournal Overwrite(JsonObject session, JsonArray cloud, double now,
        IReadOnlyDictionary<string, SyncDeletionReason>? removals = null) {
        var state = Materialized;
        var preferences = state.Metadata["preferences"]!;
        var draft = new Draft(this);
        foreach (var (name, remote) in draft.Arrive(cloud)) draft.Records[name] = remote;
        var cleaning = Cleaning(session);
        var desired = draft.Desired(NativeSyncProjection.Project(session, preferences, state.Records.Values), cleaning);
        draft.Pending.Clear();
        foreach (string name in draft.Records.Keys.Union(desired.Keys).Order(StringComparer.Ordinal).ToArray()) {
            if (draft.Records.TryGetValue(name, out var held) && cleaning.Contains(new SyncJournalRecord(held).SpaceId)) continue;
            if (desired.TryGetValue(name, out var payload)) draft.Records[name] = draft.Save(payload);
            else {
                if (new SyncJournalRecord(draft.Records[name]).Payload is { } old
                    && !SyncPayloadType.Of(old).SyncsUnder(preferences, SyncPayload.ValueOf(old))) continue;
                draft.Records[name] = draft.Delete(draft.Records[name], removals?.GetValueOrDefault(name) ?? SyncDeletionReason.Superseded, now);
            }
            draft.Pending.Add(name);
        }
        return draft.Finish();
    }

    /// The Spaces `session` is deleting on this device. Pending cleanup is
    /// local recovery state: it neither edits their records nor revives an
    /// incoming deletion of them.
    private static HashSet<Guid> Cleaning(JsonObject session) =>
        (session["spaceDeletions"] as JsonArray ?? []).Select(deletion => Id(deletion![StoredSessionCodec.Key.SpaceId])).ToHashSet();

    /// Whether every folder above `parent`, the folder a record sits in, is
    /// one of `folders` and holds a folder, so its absence is evidence.
    private static bool AncestryArrived(JsonNode? parent, Dictionary<Guid, SyncJournalRecord> folders) {
        var next = parent;
        var seen = new HashSet<Guid>();
        while (next is not null) {
            var id = Id(next);
            if (!folders.TryGetValue(id, out var record)) return false;
            if (!seen.Add(id)) return true; // Materialization rejects cycles.
            if (record.Payload is not { } folder) return false;
            next = SyncPayload.ValueOf(folder)[StoredSessionCodec.Key.ParentId];
        }
        return true;
    }

    #endregion

    #region Actions - Uploads

    /// The records that wait to upload, in the order of their names.
    internal IReadOnlyList<SyncRecordReference> PendingReferences() {
        var state = Materialized;
        return [.. state.Pending.Order(StringComparer.Ordinal).Select(name => new SyncJournalRecord(state.Records[name]).Reference)];
    }

    /// Whether the journal holds the record `reference` names.
    internal bool Holds(SyncRecordReference reference) => Materialized.Records.ContainsKey(reference.Kind.RecordName(reference.Id));

    /// The record `reference` names as the cloud transport uploads it, its
    /// body in the CloudKit form at the schema it needs, or null when the
    /// journal holds no such record or holds one this device does not send:
    /// one no client reads, or one naming an address it cannot spell as every
    /// client parses it.
    internal SyncRecord? Uploading(SyncRecordReference reference) {
        if (!Materialized.Records.TryGetValue(reference.Kind.RecordName(reference.Id), out var json)) return null;
        var record = new SyncJournalRecord(json);
        try {
            var body = SyncRecordBody.Read(record.Body, record.IsTombstone, SyncPayloadForm.Journal);
            body.RequireSendable(reference.Kind, reference.Id, record.SpaceId);
            return new(reference.Kind, reference.Id, record.SpaceId, record.Version, body.Schema, body.Bytes(SyncPayloadForm.Cloud),
                record.IsTombstone);
        } catch (UnreadableSyncPayloadException) {
            return null;
        }
    }

    /// The journal once the cloud saved `uploaded`: each record it holds at
    /// exactly the version the cloud saved no longer waits to upload. A record
    /// written again since, or no longer held, is left as it is. The records
    /// themselves do not change.
    internal NativeSyncJournal Acknowledge(IReadOnlyList<UploadedRecord> uploaded) {
        var state = Materialized;
        var queued = new HashSet<string>(state.Pending, StringComparer.Ordinal);
        foreach (var upload in uploaded) {
            string name = upload.Record.Kind.RecordName(upload.Record.Id);
            if (state.Records.TryGetValue(name, out var record) && new SyncJournalRecord(record).Version == upload.Version) queued.Remove(name);
        }
        return new(state.Metadata.DeepClone().AsObject(), state.Records, queued, stagedHistory);
    }

    /// How this journal compares with `cloud`, every record the cloud holds;
    /// see `CloudContentComparison`. A journal that `holdsNothing` counts as
    /// empty. A cloud record this build cannot read is left out, as the
    /// transport leaves it out of everything else.
    ///
    /// Both sides compare in the CloudKit form. The cloud holds each date as
    /// the seconds since 1970 some client computed from its journal's seconds
    /// since 2001, so converting this device's dates the same way reproduces
    /// the cloud's to the bit when the content is the same: a date this device
    /// uploaded converts with the same arithmetic, and one it downloaded
    /// converts back exactly. Comparing in the journal's form would see the
    /// last bit of a converted date differ where nothing did.
    internal CloudContentComparison Comparing(IReadOnlyList<SyncRecord> cloud, bool holdsNothing) {
        IReadOnlyDictionary<string, JsonObject> device = holdsNothing ? new Dictionary<string, JsonObject>() : Materialized.Records;
        var arrived = new Dictionary<string, (Guid Space, bool IsTombstone, JsonNode Body)>(StringComparer.Ordinal);
        foreach (var record in cloud) {
            if (record.Schema is < 1 or > SyncRecordBody.NewestSchema) continue;
            try {
                var body = SyncRecordBody.Read(record.Body, record.IsTombstone, SyncPayloadForm.Cloud);
                body.RequireRecord(record.Kind, record.Id, record.SpaceId);
                arrived[record.Kind.RecordName(record.Id)] = (record.SpaceId, record.IsTombstone, body.Write(SyncPayloadForm.Cloud));
            } catch (UnreadableSyncPayloadException) {
                // Left out; see the summary.
            }
        }
        bool matches = arrived.Count == device.Count && device.All(held =>
            arrived.TryGetValue(held.Key, out var other) && new SyncJournalRecord(held.Value) is var record
            && record.SpaceId == other.Space && record.IsTombstone == other.IsTombstone
            && NativeSyncEvaluator.Equivalent(CloudForm(record), other.Body));
        return new(matches, device.Count, arrived.Count,
            device.Values.Select(json => new SyncJournalRecord(json))
                .Count(record => record.KindName == SyncRecordKind.Space.Name && record.Payload is not null),
            arrived.Count(record => record.Key.StartsWith(SyncRecordKind.Space.RecordPrefix, StringComparison.Ordinal) && !record.Value.IsTombstone));
    }

    /// The body of `record`, which this journal holds, in the CloudKit form, or
    /// as the journal holds it when no client reads it.
    private static JsonNode? CloudForm(SyncJournalRecord record) {
        try {
            return SyncRecordBody.Read(record.Body, record.IsTombstone, SyncPayloadForm.Journal).Write(SyncPayloadForm.Cloud);
        } catch (UnreadableSyncPayloadException) {
            return record.Body;
        }
    }

    #endregion

    #region Actions - Encoding

    public byte[] Read() => rawBytes ?? Encode();

    /// Ensures the encoded journal fits within `MaximumBytes` without retaining
    /// or allocating a full serialized buffer on the heap.
    internal void ValidateSize() {
        if (rawBytes is not null) {
            if (rawBytes.Length > MaximumBytes) throw new BrowserRuleException(BrowserRule.SyncSizeLimit);
            return;
        }
        using var writer = new Utf8JsonWriter(Stream.Null);
        WriteTo(writer);
        writer.Flush();
        if (writer.BytesCommitted > MaximumBytes) throw new BrowserRuleException(BrowserRule.SyncSizeLimit);
    }

    private static byte[] EncodedRecord(JsonObject record) =>
        EncodedRecords.GetValue(record, static json => {
            var buffer = new ArrayBufferWriter<byte>(512);
            using (var writer = new Utf8JsonWriter(buffer)) json.WriteTo(writer);
            return buffer.WrittenSpan.ToArray();
        });

    private byte[] Encode() {
        var state = Materialized;
        var buffer = new ArrayBufferWriter<byte>(Math.Max(4096, state.Records.Count * 256));
        using (var writer = new Utf8JsonWriter(buffer)) WriteTo(writer, state);
        if (buffer.WrittenCount > MaximumBytes) throw new BrowserRuleException(BrowserRule.SyncSizeLimit);
        return buffer.WrittenSpan.ToArray();
    }

    private void WriteTo(Utf8JsonWriter writer) => WriteTo(writer, Materialized);

    private static void WriteTo(Utf8JsonWriter writer, ParsedJournal state) {
        writer.WriteStartObject();
        foreach (var (key, node) in state.Metadata) {
            writer.WritePropertyName(key);
            if (node is null) writer.WriteNullValue();
            else node.WriteTo(writer);
        }
        writer.WritePropertyName("records");
        writer.WriteStartArray();
        foreach (var (_, record) in state.Records.OrderBy(p => p.Key, StringComparer.Ordinal))
            writer.WriteRawValue(EncodedRecord(record), skipInputValidation: true);
        writer.WriteEndArray();
        writer.WritePropertyName("pendingRecordIDs");
        writer.WriteStartArray();
        foreach (var id in state.Pending.Order(StringComparer.Ordinal))
            state.Records[id][SyncJournalRecord.Key.Id]!.WriteTo(writer);
        writer.WriteEndArray();
        writer.WriteEndObject();
    }

    #endregion

    #region Mutators

    private static Dictionary<string, JsonObject> RecordMap(JsonArray values) {
        if (values.Count > MaximumRecords) throw new BrowserRuleException(BrowserRule.SyncRecordLimit);
        var result = new Dictionary<string, JsonObject>(StringComparer.Ordinal);
        foreach (var value in values) {
            NativeSyncEvaluator.ValidateRecord(value!.AsObject());
            if (!result.TryAdd(new SyncJournalRecord(value.AsObject()).Name, value.AsObject()))
                throw new BrowserRuleException(BrowserRule.DuplicateSyncRecord);
        }
        return result;
    }

    #endregion

    #region Types

    /// Per-Space history references whose sync records this journal already
    /// holds under `SyncedHistoryAndArchive`.
    private sealed record StagedHistorySnapshot(
        bool SyncedHistoryAndArchive,
        Dictionary<Guid, (IReadOnlyList<HistoryEntryState> Entries, HashSet<string> RecordNames)> Spaces);

    /// One update of the journal under way: copies of its records, of what
    /// waits to upload and of its clock, which a new journal takes only once
    /// the update completes, so a failed update changes nothing.
    private sealed class Draft {
        #region Variables

        public Dictionary<string, JsonObject> Records;
        public readonly HashSet<string> Pending;
        private readonly JsonObject fields;
        private ulong clock;

        #endregion

        #region Constructors

        public Draft(NativeSyncJournal journal) {
            var state = journal.Materialized;
            fields = state.Metadata.DeepClone().AsObject();
            Records = new(state.Records, StringComparer.Ordinal);
            Pending = new(state.Pending, StringComparer.Ordinal);
            clock = SyncJson.ULong(fields["logicalClock"]!);
        }

        #endregion

        #region Actions - Records

        /// Copies of `incoming`, records in the journal's form, by name, with
        /// the clock past every version they carry. Throws when one holds the
        /// last clock, which would leave this journal no version to write a
        /// later edit at.
        public Dictionary<string, JsonObject> Arrive(JsonArray incoming) {
            var arrived = RecordMap(incoming.DeepClone().AsArray());
            foreach (var record in arrived.Values) clock = Math.Max(clock, new SyncJournalRecord(record).Clock);
            if (clock == ulong.MaxValue) throw new BrowserRuleException(BrowserRule.SyncClockExhausted);
            return arrived;
        }

        /// The payloads by record name that `payloads` stage, each keeping the
        /// additive fields the record it replaces carried, skipping those of a
        /// Space in `cleaning`.
        public Dictionary<string, JsonObject> Desired(JsonArray payloads, IReadOnlySet<Guid> cleaning,
            HashSet<string>? preservedHistory = null) {
            var desired = new Dictionary<string, JsonObject>(StringComparer.Ordinal);
            foreach (var node in payloads) {
                var payload = node!.AsObject();
                if (cleaning.Contains(Id(PayloadSpace(payload)))) continue;
                var id = SyncJournalRecord.IdentityOf(payload);
                Records.TryGetValue(SyncJournalRecord.NameOf(id), out var previous);
                var previousPayload = previous is null ? null : new SyncJournalRecord(previous).Payload;
                // Closing and restoring a tab changes its record's kind, not the
                // tab: carry its additive fields across.
                var type = SyncPayloadType.Of(payload);
                if (previousPayload is null && type.Counterpart is { } counterpart
                    && Records.TryGetValue(counterpart.Kind.RecordName(Id(id[SyncJournalRecord.Key.Value])), out var other)
                    && new SyncJournalRecord(other).Payload is { } held)
                    previousPayload = SyncPayload.Envelope(type.Kind, type.Holding(counterpart.Subject(SyncPayload.ValueOf(held))));
                payload = NativeSyncCompatibility.Preserve(payload, previousPayload);
                string name = SyncJournalRecord.NameOf(SyncJournalRecord.IdentityOf(payload));
                if (preservedHistory?.Contains(name) == true || !desired.TryAdd(name, payload))
                    throw new BrowserRuleException(BrowserRule.DuplicateSyncRecord);
            }
            if (desired.Count + (preservedHistory?.Count ?? 0) > MaximumRecords)
                throw new BrowserRuleException(BrowserRule.SyncRecordLimit);
            return desired;
        }

        /// The record `payload` writes at the next version, keeping whatever
        /// else the record it replaces carried.
        public JsonObject Save(JsonObject payload) =>
            SyncJournalRecord.Saved(Records.GetValueOrDefault(SyncJournalRecord.NameOf(SyncJournalRecord.IdentityOf(payload))), payload,
                NextVersion());

        /// The tombstone of `previous` at the next version, deleted for
        /// `reason` at `now` in seconds since 2001.
        public JsonObject Delete(JsonObject previous, SyncDeletionReason reason, double now) {
            if (!double.IsFinite(now)) throw new BrowserRuleException(BrowserRule.InvalidSyncDate);
            return SyncJournalRecord.Deleted(previous, NextVersion(), reason, now);
        }

        /// The journal the update made.
        public NativeSyncJournal Finish() {
            if (Records.Count > MaximumRecords) throw new BrowserRuleException(BrowserRule.SyncRecordLimit);
            fields["logicalClock"] = clock;
            return new(fields, Records, Pending);
        }

        private JsonObject NextVersion() {
            if (clock == ulong.MaxValue) throw new BrowserRuleException(BrowserRule.SyncClockExhausted);
            return SyncJournalRecord.VersionOf(++clock, fields["deviceID"]!);
        }

        #endregion
    }

    #endregion
}
