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
    private readonly byte[]? rawBytes;
    private readonly int lazyRecordCount;
    private readonly int lazyPendingCount;
    private readonly Lazy<ParsedJournal> parsed;
    private readonly Lazy<byte[]> encoded;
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
        encoded = other.encoded;
    }

    private NativeSyncJournal(byte[] rawBytes, int recordCount, int pendingCount) {
        this.rawBytes = rawBytes;
        lazyRecordCount = recordCount;
        lazyPendingCount = pendingCount;
        parsed = new(() => ParseFull(this.rawBytes), LazyThreadSafetyMode.ExecutionAndPublication);
        encoded = new(() => this.rawBytes, LazyThreadSafetyMode.PublicationOnly);
    }

    /// The journal `source`, a stored journal parsed once, which it takes
    /// over: nothing else may hold it.
    internal NativeSyncJournal(JsonObject source) : this(ParseObject(source)) { }

    private NativeSyncJournal(ParsedJournal alreadyParsed) {
        parsed = new(alreadyParsed);
        encoded = new(Encode, true);
    }

    private NativeSyncJournal(JsonObject metadata, Dictionary<string, JsonObject> records, HashSet<string> pending)
        : this(new ParsedJournal(metadata, records, pending)) { }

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
    internal static void ValidateStored(ReadOnlySpan<byte> bytes, out int schemaVersion, out int recordCount, out int pendingCount) {
        if (bytes.Length is 0 or > MaximumBytes) throw new BrowserRuleException(BrowserRule.SyncSizeLimit);
        var reader = new Utf8JsonReader(bytes, new JsonReaderOptions { MaxDepth = 64 });
        if (!reader.Read() || reader.TokenType != JsonTokenType.StartObject)
            throw new JsonException("Sync journal must be a JSON object.");
        schemaVersion = 0;
        recordCount = 0;
        pendingCount = 0;
        bool hasSchemaVersion = false, hasDeviceId = false, hasLogicalClock = false,
            hasPreferences = false, hasRecords = false, hasPending = false;
        while (reader.Read()) {
            if (reader.TokenType == JsonTokenType.EndObject) break;
            if (reader.TokenType != JsonTokenType.PropertyName) throw new JsonException("Expected property name.");
            string property = reader.GetString()!;
            if (!reader.Read()) throw new JsonException("Unexpected end of journal.");
            switch (property) {
                case "schemaVersion":
                    if (reader.TokenType != JsonTokenType.Number || !TryReadInt(ref reader, out schemaVersion))
                        throw new InvalidOperationException("Invalid schemaVersion.");
                    hasSchemaVersion = true;
                    break;
                case "deviceID":
                    ValidateIdentity(ref reader);
                    hasDeviceId = true;
                    break;
                case "logicalClock":
                    if (reader.TokenType != JsonTokenType.Number || !TryReadULong(ref reader))
                        throw new InvalidOperationException("Invalid logicalClock.");
                    hasLogicalClock = true;
                    break;
                case "preferences":
                    if (reader.TokenType != JsonTokenType.StartObject)
                        throw new InvalidOperationException("Sync preferences must be an object.");
                    reader.Skip();
                    hasPreferences = true;
                    break;
                case "records":
                    if (reader.TokenType != JsonTokenType.StartArray)
                        throw new InvalidOperationException("Sync records must be an array.");
                    while (reader.Read() && reader.TokenType != JsonTokenType.EndArray) {
                        recordCount++;
                        if (recordCount > MaximumRecords) throw new BrowserRuleException(BrowserRule.SyncRecordLimit);
                        if (reader.TokenType != JsonTokenType.StartObject)
                            throw new InvalidOperationException("Sync record must be an object.");
                        reader.Skip();
                    }
                    hasRecords = true;
                    break;
                case "pendingRecordIDs":
                    if (reader.TokenType != JsonTokenType.StartArray)
                        throw new InvalidOperationException("Sync pendingRecordIDs must be an array.");
                    while (reader.Read() && reader.TokenType != JsonTokenType.EndArray) {
                        pendingCount++;
                        reader.Skip();
                    }
                    hasPending = true;
                    break;
                default:
                    reader.Skip();
                    break;
            }
        }
        if (reader.Read()) throw new JsonException("Trailing tokens after sync journal.");
        if (!hasSchemaVersion) throw new KeyNotFoundException("Missing schemaVersion.");
        if (schemaVersion > 1) return;
        if (!hasDeviceId || !hasLogicalClock || !hasPreferences || !hasRecords || !hasPending)
            throw new KeyNotFoundException("Missing required sync journal fields.");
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

    /// The journal after staging `session`, a whole session in the stored
    /// format that nothing else holds, under this journal's preferences.
    /// Records it no longer holds are deleted, where their absence authorizes a
    /// deletion, for the reason `removals` names for them by record name, else
    /// for `reason`; `now` in seconds since 2001 dates the tombstones.
    internal NativeSyncJournal Stage(JsonObject session, SyncDeletionReason reason, double now,
        IReadOnlyDictionary<string, SyncDeletionReason>? removals = null) {
        var archiveReasons = NativeSyncProjection.Items(session, StoredSessionCodec.Key.Spaces)
            .SelectMany(space => NativeSyncProjection.Items(space!, StoredSessionCodec.Key.ArchivedTabs))
            .ToDictionary(archived => Id(archived![StoredSessionCodec.Key.Tab]![StoredSessionCodec.Key.Id]),
                archived => Known(NativeSyncProjection.ArchiveReasonName(archived!)));
        return Stage(NativeSyncProjection.Project(session, Preferences, Materialized.Records.Values), archiveReasons, Cleaning(session), reason, now,
            removals);
    }

    /// The journal after staging `payloads`, everything a session holds that
    /// syncs, as `Stage(session:)` does: `archiveReasons` says why each archived
    /// tab was archived, and a record of a Space in `cleaning`, whose deletion
    /// is under way on this device, is left as it is.
    internal NativeSyncJournal Stage(JsonArray payloads, IReadOnlyDictionary<Guid, ArchiveReason> archiveReasons,
        IReadOnlySet<Guid> cleaning, SyncDeletionReason reason, double now, IReadOnlyDictionary<string, SyncDeletionReason>? removals = null) {
        var draft = new Draft(this);
        var desired = draft.Desired(payloads, cleaning);
        // Parent evidence is from the accepted journal before staging.
        var accepted = Materialized.Records.Values.Select(r => new SyncJournalRecord(r)).ToArray();
        var spaces = accepted.Where(r => r.KindName == SyncRecordKind.Space.Name).Select(r => r.SpaceId).ToHashSet();
        var folders = accepted.Where(r => r.KindName == SyncRecordKind.Folder.Name).ToDictionary(r => r.Id);
        foreach (var (name, payload) in desired.OrderBy(p => p.Key, StringComparer.Ordinal)) {
            if (draft.Records.TryGetValue(name, out var existing)
                && NativeSyncEvaluator.Equivalent(new SyncJournalRecord(existing).Payload, payload)) continue;
            draft.Records[name] = draft.Save(payload);
            draft.Pending.Add(name);
        }
        foreach (var (name, json) in draft.Records.ToArray()) {
            var record = new SyncJournalRecord(json);
            if (cleaning.Contains(record.SpaceId)) continue;
            if (record.Payload is not { } payload) continue;
            var type = SyncPayloadType.Of(payload);
            var value = SyncPayload.ValueOf(payload);
            if (!type.SyncsUnder(Preferences, value) || desired.ContainsKey(name)) continue;
            SyncDeletionReason? deletion;
            if (!type.IsPortable(value)) deletion = SyncDeletionReason.Superseded;
            else {
                if (!spaces.Contains(record.SpaceId) || !AncestryArrived(type.ParentFolder(value), folders)) continue;
                deletion = type.DeletionReason(value, archiveReasons.GetValueOrDefault(record.Id),
                    desired.ContainsKey(SyncRecordKind.Space.RecordName(record.SpaceId)), removals?.GetValueOrDefault(name) ?? reason);
            }
            if (deletion is null) continue;
            draft.Records[name] = draft.Delete(json, deletion, now);
            draft.Pending.Add(name);
        }
        return draft.Finish();
    }

    /// The journal after merging `incoming`, records in the journal's form:
    /// a record it lacks is taken, and one it holds resolves with the local
    /// copy. A resolution that is neither side's waits to upload.
    internal NativeSyncJournal Merge(JsonArray incoming) {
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
        var draft = new Draft(this);
        foreach (var (name, remote) in draft.Arrive(cloud)) draft.Records[name] = remote;
        var cleaning = Cleaning(session);
        var desired = draft.Desired(NativeSyncProjection.Project(session, Preferences, Materialized.Records.Values), cleaning);
        draft.Pending.Clear();
        foreach (string name in draft.Records.Keys.Union(desired.Keys).Order(StringComparer.Ordinal).ToArray()) {
            if (draft.Records.TryGetValue(name, out var held) && cleaning.Contains(new SyncJournalRecord(held).SpaceId)) continue;
            if (desired.TryGetValue(name, out var payload)) draft.Records[name] = draft.Save(payload);
            else {
                if (new SyncJournalRecord(draft.Records[name]).Payload is { } old
                    && !SyncPayloadType.Of(old).SyncsUnder(Preferences, SyncPayload.ValueOf(old))) continue;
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
        return new(state.Metadata.DeepClone().AsObject(), state.Records, queued);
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

    public byte[] Read() => encoded.Value;

    private byte[] Encode() {
        var state = Materialized;
        var value = state.Metadata.DeepClone().AsObject();
        value["records"] = new JsonArray(state.Records.OrderBy(p => p.Key, StringComparer.Ordinal).Select(p => p.Value.DeepClone()).ToArray());
        value["pendingRecordIDs"] = new JsonArray(state.Pending.Order(StringComparer.Ordinal)
            .Select(id => state.Records[id][SyncJournalRecord.Key.Id]!.DeepClone()).ToArray());
        var result = Encoding.UTF8.GetBytes(value.ToJsonString());
        if (result.Length > MaximumBytes) throw new BrowserRuleException(BrowserRule.SyncSizeLimit);
        return result;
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
        public Dictionary<string, JsonObject> Desired(JsonArray payloads, IReadOnlySet<Guid> cleaning) {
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
                if (!desired.TryAdd(SyncJournalRecord.NameOf(SyncJournalRecord.IdentityOf(payload)), payload))
                    throw new BrowserRuleException(BrowserRule.DuplicateSyncRecord);
            }
            if (desired.Count > MaximumRecords) throw new BrowserRuleException(BrowserRule.SyncRecordLimit);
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
