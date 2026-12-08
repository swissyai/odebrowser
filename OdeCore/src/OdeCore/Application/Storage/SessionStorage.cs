using System.Runtime.InteropServices;
using System.Security.Cryptography;

using OdeCore.Contracts;

namespace OdeCore.Application;

/// The session file the core owns: `session.sqlite` in the host's storage
/// directory, with the table, part names and pragmas every earlier release
/// used, so a rollback build still reads it.
///
/// One connection writes the file, one writer at a time. Accepted revisions
/// are saved behind by one worker thread, which gathers them for a moment,
/// always writes the newest one and never an older revision over a newer
/// one. Durable saves write on the caller's thread before the revision is
/// published. A journal is always written in one transaction with the newest
/// accepted session, so the journal is never ahead of the session on disk.
/// Parts whose bytes did not change are not rewritten.
///
/// Everything the file is handed to write takes the next file revision: each
/// accepted session revision and each change to this device's saved windows.
/// `PendingRevision` answers the newest one not on disk yet, and `Saved`
/// announces each newer revision up to which everything is on disk.
///
/// The writer lock is never taken while the session gate is held, and changes
/// are announced only after every storage lock is released.
internal sealed class SessionStorage : IDisposable {
    #region Types

    /// The newest value of one kind the file was handed and has not written.
    /// It supersedes every earlier one, so writing it writes them all:
    /// `Revision` is the file revision it was handed at, and `Since` the
    /// oldest file revision of its kind still unwritten.
    private sealed record Unwritten<T>(T Value, ulong Revision, ulong Since) {
        #region Actions - Revisions

        /// `value`, handed at `revision`, in place of `earlier`.
        public static Unwritten<T> Replacing(Unwritten<T>? earlier, T value, ulong revision) =>
            new(value, revision, earlier?.Since ?? revision);

        /// What stays unwritten once the value handed at `written` is on disk:
        /// nothing when that was this one, or this newer one.
        public Unwritten<T>? After(ulong written) =>
            Revision <= written ? null : this with { Since = Math.Max(Since, written + 1) };

        #endregion
    }

    private readonly record struct Hash256(ulong P0, ulong P1, ulong P2, ulong P3);

    /// Fixed-size digest of a stored checkpoint part so `SessionStorage`
    /// detects unchanged parts without pinning multi-megabyte `byte[]` blobs.
    private readonly record struct PartDigest(int Length, Hash256 Sha256) {
        public static PartDigest Of(ReadOnlySpan<byte> data) {
            Span<byte> hash = stackalloc byte[32];
            SHA256.HashData(data, hash);
            return new(data.Length, new(
                MemoryMarshal.Read<ulong>(hash),
                MemoryMarshal.Read<ulong>(hash.Slice(8)),
                MemoryMarshal.Read<ulong>(hash.Slice(16)),
                MemoryMarshal.Read<ulong>(hash.Slice(24))));
        }
    }

    #endregion

    #region Variables

    public const string FileName = "session.sqlite";
    private const string RecoveryFileName = "session.recovery.sqlite";
    private const string RestoreMarkerSuffix = ".restore-pending";
    /// Beside the file while the cloud transport owes a full pull: the file
    /// holds a seed that stands in for an unreadable installed session, or a
    /// restored journal that its newer cursor cannot describe. The transport
    /// removes it once it has opted in.
    private const string CloudRecoverySuffix = ".cloud-recovery";
    private const string PreservedDirectoryPrefix = "Recovery-";
    private const string TemporaryExtension = ".sqlite";
    private static readonly string[] SidecarSuffixes = ["-wal", "-shm"];
    /// The rollback journal SQLite keeps beside a checkpoint copy while it writes.
    private const string RollbackJournalSuffix = "-journal";
    private const int StorageVersion = 1;
    /// How long the worker gathers revisions after the first unwritten one
    /// before saving the newest. A page load reports its address, title and
    /// icon in quick succession, and each would otherwise encode and commit
    /// the whole session on its own.
    private static readonly TimeSpan SaveBehindDelay = TimeSpan.FromMilliseconds(500);
    private static readonly TimeSpan TitleSaveBehindDelay = TimeSpan.FromSeconds(5);
    private const UnixFileMode OwnerOnly = UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute;

    private readonly SqliteConnection connection;
    private readonly Action<Change> announce;
    private readonly Thread worker;
    /// Guards what is unwritten, the revisions handed out and the worker's
    /// wake-up; the worker waits on it.
    private readonly object queue = new();
    /// One writer at a time, and the only owner of the connection.
    private readonly Lock writing = new();
    /// Digests of every part the file holds, as last committed.
    private readonly Dictionary<string, PartDigest> written;
    private SessionState? writtenSession;
    private NativeSyncJournal? writtenJournal;
    /// The newest accepted session revision not yet written.
    private Unwritten<(SessionState Session, ulong Revision)>? pending;
    /// The newest device records not yet written, and those the file holds,
    /// or null while the file's device store was never read.
    private Unwritten<DeviceRecords>? pendingDevice;
    private DeviceRecords? writtenDevice;
    /// The newest session revision handed to the file or saved durably, and
    /// the newest one the file holds.
    private ulong handedRevision, writtenRevision;
    /// The newest file revision handed out, and the newest one `Saved` named.
    private ulong fileRevision, savedRevision;
    private bool pendingIsNew, stopping, closed;
    private long pendingDeadline;
    /// The newest dated copy this launch took, and how many Spaces and tabs
    /// the person removed since; written beside the copies when it changed.
    /// Guarded by the queue lock.
    private string? removedSince;
    private RecoveryGenerations.Counts removedByPerson;
    private bool removedChanged;
    /// Whether a caller waits for what is unwritten, so the worker saves it
    /// without gathering later revisions first.
    private bool expedited;
    /// Whether the background worker should write the deferred launch recovery
    /// copy as soon as possible. Guarded by the queue lock.
    private bool recoveryRequested;
    /// The pre-repair session waiting to be preserved as this launch's
    /// recovery checkpoint. Guarded by the writer lock.
    private (SessionState Loaded, DateTimeOffset Now)? pendingRecovery;

    /// Whether a launch recovery checkpoint is still waiting to be written.
    internal bool HasPendingRecovery {
        get {
            lock (writing) return pendingRecovery is not null;
        }
    }

    public string Directory { get; }

    /// What the device store held when the file was opened, or nothing while
    /// it could not be read.
    public DeviceRecords Device { get; }

    /// Why the device store could not be read when the file was opened, or
    /// null when it was read. A store that reads as empty is a new one; one
    /// that does not read still holds this device's records, so while this is
    /// set nothing is written to it: a write would replace records that were
    /// never read with the empty ones this launch started from. The next
    /// launch that reads the store finds them as they were.
    public StorageFailure? DeviceUnreadable { get; }

    /// The cloud transport's state the device store held when the file was
    /// opened, or null while it held none.
    public CloudTransportRecord? CloudTransport { get; }

    /// Whether a restore or a replaced session left the cloud-recovery marker
    /// beside the file for the transport to start over from a full pull.
    public bool CloudRecoveryRequested => File.Exists(Path.Combine(Directory, FileName) + CloudRecoverySuffix);

    /// The newest file revision handed to the file and not yet on disk, or null.
    public ulong? PendingRevision {
        get {
            lock (queue) return WrittenThrough < fileRevision ? fileRevision : null;
        }
    }

    /// What `PRAGMA name` answers on the connection that writes the file.
    internal string Pragma(string name) {
        lock (writing) {
            RequireOpen();
            return connection.Pragma(name);
        }
    }

    /// Whether the file holds a session.
    public bool HoldsSession {
        get {
            lock (writing) return written.ContainsKey(StoragePart.Core.Name);
        }
    }

    /// How many times `Open` read the `checkpoint` table from SQLite.
    internal int OpenPartReads { get; }

    /// The newest file revision up to which everything is on disk. The caller
    /// holds the queue lock.
    private ulong WrittenThrough => Math.Min(pending?.Since ?? fileRevision + 1, pendingDevice?.Since ?? fileRevision + 1) - 1;

    #endregion

    #region Constructors

    private SessionStorage(string directory, SqliteConnection connection, Dictionary<string, byte[]> parts,
        NativeSyncJournal? journal, DeviceRecords device, StorageFailure? deviceUnreadable, CloudTransportRecord? cloudTransport,
        Action<Change> announce, int openPartReads) {
        Directory = directory;
        this.connection = connection;
        written = new Dictionary<string, PartDigest>(parts.Count, StringComparer.Ordinal);
        foreach (var (name, data) in parts) written[name] = PartDigest.Of(data);
        OpenPartReads = openPartReads;
        Device = device;
        DeviceUnreadable = deviceUnreadable;
        CloudTransport = cloudTransport;
        writtenDevice = deviceUnreadable is null ? device : null;
        writtenJournal = journal;
        this.announce = announce;
        worker = new Thread(Run) { IsBackground = true, Name = "Ode session storage" };
        worker.Start();
    }

    /// Opens `session.sqlite` in `directory`, creating both when absent, and
    /// answers what it held in `loaded`. An existing file is validated
    /// read-only first, because a writable connection may replay or truncate a
    /// damaged WAL that recovery still needs. Throws `Rejected` naming why the
    /// file cannot be used. A device store that does not read is announced as
    /// `StorageFailed` and left as it is; see `DeviceUnreadable`.
    public static SessionStorage Open(string directory, Action<Change> announce, out StoredSession loaded) {
        ArgumentException.ThrowIfNullOrWhiteSpace(directory);
        ArgumentNullException.ThrowIfNull(announce);
        string path = Path.Combine(directory, FileName);
        if (File.Exists(path + RestoreMarkerSuffix)) throw new Rejected(new StorageRestoreInterrupted());
        try {
            CreateDirectory(directory);
            var validated = File.Exists(path) ? Validate(path) : null;
            int partReads = validated is null ? 0 : 1;
            var connection = SqliteConnection.Open(path, Sqlite.OpenReadWrite | Sqlite.OpenCreate);
            try {
                EnsureOpenSchema(connection);
                Dictionary<string, byte[]> parts;
                if (validated is { } earlier) {
                    parts = earlier.Parts;
                    loaded = earlier.Session;
                } else {
                    parts = ReadAll(connection);
                    partReads++;
                    loaded = StoredSession.Decode(parts);
                }
                var device = ReadDevice(connection, out var deviceUnreadable);
                var storage = new SessionStorage(directory, connection, parts, loaded.Journal, device, deviceUnreadable,
                    ReadCloudTransport(connection), announce, partReads);
                if (deviceUnreadable is { } reason) announce(new StorageFailed(reason));
                return storage;
            } catch {
                connection.Dispose();
                throw;
            }
        } catch (StorageException error) {
            throw new Rejected(new StorageUnreadable(error.Reason));
        } catch (IOException) {
            throw new Rejected(new StorageUnreadable(StorageFailure.Unavailable));
        } catch (UnauthorizedAccessException) {
            throw new Rejected(new StorageUnreadable(StorageFailure.ReadOnly));
        }
    }

    #endregion

    #region Actions - Opening

    private static void CreateDirectory(string directory) {
        if (OperatingSystem.IsWindows()) System.IO.Directory.CreateDirectory(directory);
        else System.IO.Directory.CreateDirectory(directory, OwnerOnly);
    }

    private static void EnsureOpenSchema(SqliteConnection connection) {
        int version = connection.ReadUserVersion();
        RequireVersion(version);
        if (!string.Equals(connection.ReadJournalMode(), "wal", StringComparison.OrdinalIgnoreCase)) {
            connection.Execute("PRAGMA journal_mode=WAL");
        }
        connection.Execute("PRAGMA journal_size_limit=4194304");
        connection.Execute("PRAGMA synchronous=FULL");
        if (version != StorageVersion || !connection.HasExpectedSchema()) {
            connection.InTransaction(() => {
                connection.Execute("CREATE TABLE IF NOT EXISTS checkpoint (part TEXT PRIMARY KEY, data BLOB NOT NULL)");
                connection.CreateDeviceTables();
                if (version != StorageVersion) connection.Execute($"PRAGMA user_version={StorageVersion}");
            });
        }
    }

    private static string[] WithSidecars(string path) => [path, .. SidecarSuffixes.Select(suffix => path + suffix)];

    /// Reads and decodes an existing file through a read-only connection. A
    /// cleanly closed WAL database has no sidecar, and a read-only connection
    /// cannot recreate one, so a file without a WAL is read as immutable.
    private static (Dictionary<string, byte[]> Parts, StoredSession Session)? Validate(string path) {
        bool standalone = !File.Exists(path + SidecarSuffixes[0]);
        string source = standalone ? new Uri(path).AbsoluteUri + "?immutable=1" : path;
        using var validation = SqliteConnection.Open(source, Sqlite.OpenReadOnly | Sqlite.OpenUri);
        int version = validation.ReadUserVersion();
        RequireVersion(version);
        if (version != StorageVersion) return null;
        var parts = ReadAll(validation);
        return (parts, StoredSession.Decode(parts));
    }

    private static void RequireVersion(int version) {
        if (version > StorageVersion) throw new Rejected(new StorageFromNewerApp());
        if (version < 0) throw new Rejected(new StorageUnreadable(StorageFailure.Damaged));
    }

    /// The device store, or empty records with why it cannot be read in
    /// `unreadable`: the session never depends on it, so the file still opens,
    /// but the store is not written to while its records were never read.
    private static DeviceRecords ReadDevice(SqliteConnection source, out StorageFailure? unreadable) {
        try {
            unreadable = null;
            return source.ReadDevice();
        } catch (StorageException error) {
            unreadable = error.Reason;
            return DeviceRecords.Empty;
        }
    }

    /// The cloud transport's state, or null when the store keeps none or it
    /// cannot be read: the transport then starts over from a full pull.
    private static CloudTransportRecord? ReadCloudTransport(SqliteConnection source) {
        try {
            return source.ReadCloudTransport();
        } catch (StorageException) {
            return null;
        }
    }

    private static Dictionary<string, byte[]> ReadAll(SqliteConnection source) =>
        source.Parts().ToDictionary(part => part, part => source.Read(part)!, StringComparer.Ordinal);

    #endregion

    #region Actions - Saving

    /// Hands the worker a published revision to save behind, at the next file
    /// revision, coalescing for `delay` (or `SaveBehindDelay` when null).
    /// A revision no newer than one already handed or saved durably is ignored.
    public void Enqueue(SessionState session, ulong revision, TimeSpan? delay = null) {
        ArgumentNullException.ThrowIfNull(session);
        lock (queue) {
            if (stopping || revision <= handedRevision) return;
            handedRevision = revision;
            pending = Unwritten<(SessionState, ulong)>.Replacing(pending, (session, revision), ++fileRevision);
            SchedulePendingLocked(delay ?? SaveBehindDelay);
            Monitor.Pulse(queue);
        }
    }

    internal static TimeSpan TitleSaveDelay => TitleSaveBehindDelay;

    private void SchedulePendingLocked(TimeSpan delay) {
        long desired = System.Diagnostics.Stopwatch.GetTimestamp()
            + delay.Ticks * System.Diagnostics.Stopwatch.Frequency / TimeSpan.TicksPerSecond;
        pendingDeadline = pendingIsNew ? Math.Min(pendingDeadline, desired) : desired;
        pendingIsNew = true;
    }

    /// Writes `session` at `revision`, with `journal` when it changed, before
    /// returning; `encoded` holds parts already encoded for it. Throws
    /// `StorageException` and leaves the file as it was when the write fails.
    public void Save(SessionState session, ulong revision, NativeSyncJournal? journal = null,
        NativeSessionCheckpoint? encoded = null) {
        ArgumentNullException.ThrowIfNull(session);
        Announce(Write(session, revision, journal, encoded));
    }

    /// Writes `journal` before returning, in one transaction with the newest
    /// accepted session that is not on disk yet.
    public void SaveJournal(NativeSyncJournal journal) {
        ArgumentNullException.ThrowIfNull(journal);
        Announce(Write(null, 0, journal));
    }

    /// Writes the first session into a file that holds none, with the journal
    /// that goes with it. Throws `StorageException` when the write fails.
    public void Install(SessionState session, NativeSyncJournal? journal) {
        ArgumentNullException.ThrowIfNull(session);
        lock (writing) {
            RequireOpen();
            if (written.ContainsKey(StoragePart.Core.Name)) throw new InvalidOperationException("The file already holds a session.");
            WriteParts(session, journal);
        }
    }

    /// Hands the worker the device records to save behind, at the next file
    /// revision. The newest records replace any that are still pending.
    /// Records are not handed over while the device store was never read.
    public void EnqueueDevice(DeviceRecords records) {
        ArgumentNullException.ThrowIfNull(records);
        if (DeviceUnreadable is not null) return;
        lock (queue) {
            if (stopping) return;
            pendingDevice = Unwritten<DeviceRecords>.Replacing(pendingDevice, records, ++fileRevision);
            SchedulePendingLocked(SaveBehindDelay);
            Monitor.Pulse(queue);
        }
    }

    /// Writes the cloud transport's state, when `record` holds one, and the
    /// change of its server fields, with `adoption`'s marker when it is one,
    /// in one transaction before returning. Throws `StorageException` and
    /// leaves the file as it was when the write fails.
    public void SaveCloudTransport(CloudTransportRecord? record, CloudFieldWrite? fields, DeviceAdoption? adoption) {
        lock (writing) {
            RequireOpen();
            connection.InTransaction(() => {
                if (record is not null) connection.WriteCloudTransport(record);
                if (fields is not null) connection.WriteCloudFields(fields.Clearing, fields.Updated, fields.Removed);
                if (adoption is not null) connection.MarkAdopted(adoption);
            });
        }
    }

    /// The server fields the device store keeps of `names`. Throws
    /// `StorageException` when they cannot be read.
    public IReadOnlyList<CloudRecordFields> CloudFields(IReadOnlyList<string> names) {
        ArgumentNullException.ThrowIfNull(names);
        lock (writing) {
            RequireOpen();
            return connection.ReadCloudFields(names);
        }
    }

    /// Writes the device records before returning, in place of every record
    /// handed to the worker before them: the caller reads and saves them under
    /// the device lock, so they are the newest. Throws `StorageException` and
    /// leaves the file as it was when the write fails, or when the device
    /// store was never read.
    public void SaveDevice(DeviceRecords records) {
        ArgumentNullException.ThrowIfNull(records);
        Saved? saved;
        lock (writing) {
            RequireOpen();
            RequireDeviceRead();
            connection.InTransaction(() => connection.WriteDevice(records, writtenDevice));
            writtenDevice = records;
            lock (queue) {
                pendingDevice = null;
                saved = Advance();
            }
        }
        Announce(saved);
    }

    /// Has the worker save what is unwritten now instead of after its delay,
    /// for a caller about to wait until it is on disk. That includes what a
    /// failed write left unwritten, which nothing else would retry until the
    /// next edit; the retry's `Saved` or `StorageFailed` releases the caller.
    public void Expedite() {
        lock (queue) {
            if (pending is null && pendingDevice is null) return;
            pendingDeadline = System.Diagnostics.Stopwatch.GetTimestamp();
            pendingIsNew = true;
            expedited = true;
            Monitor.Pulse(queue);
        }
    }

    private void Run() {
        while (true) {
            var (takeRecovery, writePending) = NextWorkerWork();
            if (!takeRecovery && !writePending) return;
            if (takeRecovery) WritePendingRecoveryCheckpoint();
            if (writePending) {
                Announce(WriteBehind());
                Announce(WriteDeviceBehind());
                WriteRemovedBehind();
            }
        }
    }

    private (bool TakeRecovery, bool WritePending) NextWorkerWork() {
        bool takeRecovery = false;
        bool writePending = false;
        lock (queue) {
            while (!pendingIsNew && !recoveryRequested && !stopping) Monitor.Wait(queue);
            if (!pendingIsNew && !recoveryRequested) return (false, false);
            if (recoveryRequested) {
                takeRecovery = true;
                recoveryRequested = false;
            }
            if (pendingIsNew) {
                WaitPendingDeadlineLocked();
                if (recoveryRequested) {
                    takeRecovery = true;
                    recoveryRequested = false;
                }
                if (pendingIsNew && (stopping || expedited || System.Diagnostics.Stopwatch.GetTimestamp() >= pendingDeadline)) {
                    pendingIsNew = false;
                    expedited = false;
                    pendingDeadline = 0;
                    writePending = true;
                }
            }
        }
        return (takeRecovery, writePending);
    }

    private void WaitPendingDeadlineLocked() {
        while (!stopping && !expedited && !recoveryRequested) {
            long remainingTicks = pendingDeadline - System.Diagnostics.Stopwatch.GetTimestamp();
            if (remainingTicks <= 0) break;
            long remainingMs = Math.Max(1,
                (remainingTicks * 1000 + System.Diagnostics.Stopwatch.Frequency - 1) / System.Diagnostics.Stopwatch.Frequency);
            Monitor.Wait(queue, TimeSpan.FromMilliseconds(remainingMs));
        }
    }

    /// Notes what the person's own edit removed, from `previous` to `next`,
    /// which explains a session that is smaller at the next launch than the
    /// copy this launch took.
    public void NoteRemovedByPerson(SessionState previous, SessionState next) {
        if (ReferenceEquals(previous.Spaces, next.Spaces)) return;
        var removed = RecoveryGenerations.Counts.Removed(previous, next);
        if (removed == default) return;
        lock (queue) {
            if (stopping) return;
            removedByPerson += removed;
            removedChanged = true;
            SchedulePendingLocked(SaveBehindDelay);
            Monitor.Pulse(queue);
        }
    }

    /// Writes what the person removed since this launch's copy, when it
    /// changed. A record that cannot be written now is written with the next.
    private void WriteRemovedBehind() {
        string since;
        RecoveryGenerations.Counts removed;
        lock (queue) {
            if (!removedChanged || removedSince is null) return;
            (since, removed, removedChanged) = (removedSince, removedByPerson, false);
        }
        try {
            RecoveryGenerations.RecordRemoved(Directory, since, removed);
        } catch (Exception error) when (error is IOException or UnauthorizedAccessException) {
            lock (queue) removedChanged = true;
        }
    }

    /// Saves the newest pending device records, answering `Saved` when the
    /// file now holds a newer file revision. What is owed is read under the
    /// writer lock, so records a durable save superseded are never written over
    /// it. A failure is published, and the records stay pending for the next
    /// attempt.
    private Change? WriteDeviceBehind() {
        try {
            lock (writing) {
                Unwritten<DeviceRecords>? owed;
                lock (queue) owed = pendingDevice;
                if (owed is null) return null;
                var records = owed.Value;
                RequireOpen();
                if (!records.Equals(writtenDevice)) connection.InTransaction(() => connection.WriteDevice(records, writtenDevice));
                writtenDevice = records;
                lock (queue) {
                    pendingDevice = pendingDevice?.After(owed.Revision);
                    return Advance();
                }
            }
        } catch (Exception error) {
            return new StorageFailed(error is StorageException storage ? storage.Reason : StorageFailure.Unavailable);
        }
    }

    /// Saves the newest pending revision. A failure is published, and the
    /// revision stays pending for the next attempt.
    private Change? WriteBehind() {
        try {
            return Write(null, 0, null);
        } catch (Exception error) {
            return new StorageFailed(error is StorageException storage ? storage.Reason : StorageFailure.Unavailable);
        }
    }

    /// Writes one transaction under the writer lock: `session` or, without
    /// one, the newest pending revision, and `journal`. A durable `session`
    /// takes the next file revision once it is written. Answers `Saved` when
    /// the file now holds a newer file revision.
    private Saved? Write(SessionState? session, ulong revision, NativeSyncJournal? journal,
        NativeSessionCheckpoint? encoded = null) {
        lock (writing) {
            RequireOpen();
            EnsurePendingRecoverySavedLocked();
            Unwritten<(SessionState Session, ulong Revision)>? owed = null;
            if (session is null) {
                lock (queue) {
                    if (pending is { } next && next.Value.Revision > writtenRevision) {
                        owed = next;
                        (session, revision) = next.Value;
                    }
                }
            } else if (revision <= writtenRevision) {
                throw new InvalidOperationException("A durable save must be newer than the file.");
            }
            if (session is null && journal is null) return null;
            WriteParts(session, journal, encoded);
            if (session is null) return null;
            writtenRevision = revision;
            lock (queue) {
                if (owed is not null) {
                    pending = pending?.After(owed.Revision);
                } else {
                    handedRevision = Math.Max(handedRevision, revision);
                    fileRevision++;
                    if (pending is { } superseded && superseded.Value.Revision <= revision) pending = null;
                }
                return Advance();
            }
        }
    }

    /// `Saved` for the newest file revision up to which everything is on
    /// disk, when `Saved` has not named it yet. The caller holds the queue lock.
    private Saved? Advance() {
        var through = WrittenThrough;
        if (through <= savedRevision) return null;
        savedRevision = through;
        return new Saved(checked((long)through));
    }

    /// Writes every part of `session` and `journal` whose bytes changed, in
    /// one transaction. The caller holds the writer lock.
    private void WriteParts(SessionState? session, NativeSyncJournal? journal, NativeSessionCheckpoint? encoded = null) {
        var puts = new List<(string Part, byte[] Data)>();
        var removals = new List<string>();
        if (session is not null) {
            var checkpoint = encoded ?? new NativeSessionCheckpoint(session);
            AddIfChanged(puts, StoragePart.Core, checkpoint.Core());
            var previous = writtenSession?.Spaces.ToDictionary(space => space.Id) ?? [];
            var retained = new HashSet<string>(StringComparer.Ordinal);
            foreach (var space in session.Spaces) {
                var part = StoragePart.History(space.Id);
                retained.Add(part.Name);
                // History that is the same list the file already holds needs no encoding.
                if (written.ContainsKey(part.Name) && previous.TryGetValue(space.Id, out var earlier)
                    && ReferenceEquals(earlier.History, space.History)) continue;
                AddIfChanged(puts, part, checkpoint.History(space.Id));
            }
            removals.AddRange(written.Keys.Where(name => new StoragePart(name).IsHistory && !retained.Contains(name)));
        }
        if (journal is not null && !ReferenceEquals(journal, writtenJournal)) AddIfChanged(puts, StoragePart.Journal, journal.Read());
        if (puts.Count > 0 || removals.Count > 0) {
            connection.InTransaction(() => {
                foreach (var (part, data) in puts) connection.Write(part, data);
                foreach (var part in removals) connection.Remove(part);
            });
            foreach (var (part, data) in puts) written[part] = PartDigest.Of(data);
            foreach (var part in removals) written.Remove(part);
        }
        if (session is not null) writtenSession = session;
        if (journal is not null) writtenJournal = journal;
    }

    private void AddIfChanged(List<(string Part, byte[] Data)> puts, StoragePart part, byte[] data) {
        var digest = PartDigest.Of(data);
        if (!written.TryGetValue(part.Name, out var current) || !current.Equals(digest)) puts.Add((part.Name, data));
    }

    private void RequireOpen() {
        if (closed) throw new StorageException(StorageFailure.Unavailable, "The session file is closed.");
    }

    private void RequireDeviceRead() {
        if (DeviceUnreadable is { } reason)
            throw new StorageException(reason, "The device store was not read when the file opened, so it is not written.");
    }

    private void Announce(Change? change) {
        if (change is not null) announce(change);
    }

    #endregion

    #region Actions - Recovery

    /// Evaluates whether the loaded session lost more than half of the newest
    /// checkpoint's Spaces or tabs (updating `Checkpoints/held` synchronously so
    /// held-copy UI reads it before the first window), and defers the heavy
    /// backup/copy/flush work to the background storage worker or before the
    /// first write to `checkpoint`.
    public void ScheduleRecoveryCheckpoint(SessionState loaded, DateTimeOffset now) {
        ArgumentNullException.ThrowIfNull(loaded);
        lock (writing) {
            RequireOpen();
            if (!written.ContainsKey(StoragePart.Core.Name) || !written.ContainsKey(StoragePart.Journal.Name)) return;
            AdoptStandaloneCheckpoint(Directory);
            var counts = RecoveryGenerations.Counts.Of(loaded);
            var newest = RecoveryGenerations.List(Directory).FirstOrDefault();
            bool lost = newest is not null && RecoveryGenerations.LostMoreThanHalf(
                new(newest.Spaces, newest.Tabs), counts, RecoveryGenerations.Removed(Directory, newest.Name));
            if (lost && RecoveryGenerations.Held(Directory) is null) RecoveryGenerations.Hold(Directory, newest!.Name);
            pendingRecovery = (loaded, now);
        }
    }

    /// Wakes the background storage worker to take any deferred launch recovery
    /// checkpoint immediately without blocking the caller.
    public void RequestRecoveryCheckpoint() {
        lock (writing) {
            if (pendingRecovery is null) return;
        }
        lock (queue) {
            if (stopping) return;
            recoveryRequested = true;
            Monitor.Pulse(queue);
        }
    }

    private void WritePendingRecoveryCheckpoint() {
        try {
            lock (writing) {
                if (closed) return;
                EnsurePendingRecoverySavedLocked();
            }
        } catch (Exception error) when (error is StorageException or IOException or UnauthorizedAccessException) {
            // A launch that cannot preserve a copy still opens the session it read.
        }
    }

    private void EnsurePendingRecoverySavedLocked() {
        if (pendingRecovery is not { } deferred) return;
        pendingRecovery = null;
        SaveRecoveryCheckpointLocked(deferred.Loaded, deferred.Now, evaluateHold: false);
    }

    /// Preserves the file as it is now, WAL included, as a dated copy in
    /// `Checkpoints` beside it, when it holds both a session and a journal.
    /// `loaded` is the session the file holds. When it has lost more than half
    /// of the Spaces or of the tabs the newest copy held, beyond what the
    /// person removed since, that copy is held back from rotation and stays
    /// the standalone recovery checkpoint a restore returns to; otherwise the
    /// new copy becomes that checkpoint. Copies the rotation no longer keeps
    /// are removed.
    public void SaveRecoveryCheckpoint(SessionState loaded, DateTimeOffset now) {
        ArgumentNullException.ThrowIfNull(loaded);
        lock (writing) {
            RequireOpen();
            pendingRecovery = null;
            SaveRecoveryCheckpointLocked(loaded, now, evaluateHold: true);
        }
    }

    private void SaveRecoveryCheckpointLocked(SessionState loaded, DateTimeOffset now, bool evaluateHold) {
        if (!written.ContainsKey(StoragePart.Core.Name) || !written.ContainsKey(StoragePart.Journal.Name)) return;
        if (evaluateHold) AdoptStandaloneCheckpoint(Directory);
        var counts = RecoveryGenerations.Counts.Of(loaded);
        var newest = evaluateHold ? RecoveryGenerations.List(Directory).FirstOrDefault() : null;
        bool lost = evaluateHold && newest is not null && RecoveryGenerations.LostMoreThanHalf(
            new(newest.Spaces, newest.Tabs), counts, RecoveryGenerations.Removed(Directory, newest.Name));
        string temporary = TemporaryPath(Directory);
        string? copy = null;
        try {
            connection.Backup(temporary);
            copy = TemporaryPath(Directory);
            File.Copy(temporary, copy);
            // The copy reaches the disk before its name does, so a name in the folder is a whole file.
            using (var copied = new FileStream(copy, FileMode.Open, FileAccess.Write)) copied.Flush(flushToDisk: true);
            string name = RecoveryGenerations.Install(Directory, copy, now, counts);
            copy = null;
            if (lost && RecoveryGenerations.Held(Directory) is null) RecoveryGenerations.Hold(Directory, newest!.Name);
            if (RecoveryGenerations.Held(Directory) is null)
                File.Move(temporary, Path.Combine(Directory, RecoveryFileName), overwrite: true);
            RecoveryGenerations.RecordRemoved(Directory, name, default);
            lock (queue) (removedSince, removedByPerson, removedChanged) = (name, default, false);
            RecoveryGenerations.Prune(Directory, now);
        } finally {
            foreach (var file in SidecarSuffixes.Select(suffix => temporary + suffix).Prepend(temporary)) File.Delete(file);
            if (copy is not null) File.Delete(copy);
        }
    }

    /// Keeps the file as it is now, WAL included, as a copy in `Checkpoints`
    /// named for the version `updateTo` an update is about to install, so the
    /// session from before the update can be restored after it. A copy kept
    /// earlier for the same version is replaced; the rotation keeps the newest
    /// few versions' copies. `current` is the session the file holds.
    public void SaveUpdateCopy(SessionState current, DateTimeOffset now, string updateTo) {
        ArgumentNullException.ThrowIfNull(current);
        if (!RecoveryGenerations.IsUpdateVersion(updateTo)) throw new ArgumentException("Not a version a copy can be named for.", nameof(updateTo));
        lock (writing) {
            RequireOpen();
            EnsurePendingRecoverySavedLocked();
            if (!written.ContainsKey(StoragePart.Core.Name) || !written.ContainsKey(StoragePart.Journal.Name)) return;
            var earlier = RecoveryGenerations.List(Directory).Where(generation => generation.UpdateTo == updateTo && !generation.Held).ToList();
            string temporary = TemporaryPath(Directory);
            try {
                connection.Backup(temporary);
                RecoveryGenerations.Install(Directory, temporary, now, RecoveryGenerations.Counts.Of(current), updateTo);
                foreach (var generation in earlier) {
                    try {
                        File.Delete(Path.Combine(Directory, RecoveryGenerations.DirectoryName, generation.Name));
                    } catch (IOException) {
                    } catch (UnauthorizedAccessException) {
                    }
                }
                RecoveryGenerations.Prune(Directory, now);
            } finally {
                foreach (var file in SidecarSuffixes.Select(suffix => temporary + suffix).Prepend(temporary)) File.Delete(file);
            }
        }
    }

    private static string TemporaryPath(string directory) =>
        Path.Combine(directory, Guid.NewGuid().ToString("D").ToUpperInvariant() + TemporaryExtension);

    /// Keeps the standalone checkpoint an earlier release left as the first
    /// dated copy, when there are none yet and every part of it decodes.
    private static void AdoptStandaloneCheckpoint(string directory) {
        string standalone = Path.Combine(directory, RecoveryFileName);
        if (RecoveryGenerations.List(directory).Count > 0 || !File.Exists(standalone)) return;
        RecoveryGenerations.Counts counts;
        try {
            if (Validate(standalone) is not { Session.Session: { } session }) return;
            counts = RecoveryGenerations.Counts.Of(session);
        } catch (Exception error) when (error is Rejected or StorageException or IOException) {
            return;
        }
        string copy = TemporaryPath(directory);
        try {
            File.Copy(standalone, copy);
            RecoveryGenerations.Install(directory, copy, File.GetLastWriteTimeUtc(standalone), counts);
        } catch (Exception error) when (error is IOException or UnauthorizedAccessException) {
        } finally {
            if (File.Exists(copy)) File.Delete(copy);
        }
    }

    /// Leaves the cloud-recovery marker beside the file, before the seed that
    /// stands in for an unreadable installed session is written.
    public void RequestCloudRecovery() => RequestCloudRecovery(Path.Combine(Directory, FileName));

    /// Removes the cloud-recovery marker once the transport's state starts
    /// over. A marker that cannot be removed is honoured again next launch,
    /// which pulls everything again and changes nothing else.
    public void ConsumeCloudRecovery() {
        try {
            File.Delete(Path.Combine(Directory, FileName) + CloudRecoverySuffix);
        } catch (IOException) {
        } catch (UnauthorizedAccessException) {
        }
    }

    private static void RequestCloudRecovery(string path) => File.WriteAllBytes(path + CloudRecoverySuffix, []);

    /// Replaces the file in `directory` with its recovery checkpoint while no
    /// core has it open. The checkpoint is validated read-only first, and the
    /// file is touched only once a copy of it with every part decoded is ready:
    /// that copy's journal gets a new device identity, so it never reissues a
    /// version it issued after the checkpoint. The file and its sidecars are
    /// preserved in a `Recovery-` directory beside it, and the restore marker
    /// names that directory until the copy is in place, so an interrupted
    /// restore refuses the directory instead of starting a fresh session. The
    /// cloud-recovery marker stays for the transport. Throws `Rejected`.
    ///
    /// The standalone checkpoint is tried first, then a copy a launch held
    /// back, then the dated copies newest first: a copy that does not decode
    /// is passed over before anything is touched. The file as it is now, when
    /// it decodes, is kept first as a dated copy marked as taken before the
    /// restore, so the restore can be undone from the list.
    public static void Restore(string directory) {
        ArgumentException.ThrowIfNullOrWhiteSpace(directory);
        KeepBeforeRestore(directory);
        var candidates = new List<string> { Path.Combine(directory, RecoveryFileName) };
        var generations = RecoveryGenerations.List(directory);
        // A copy kept before an earlier restore is the session that restore
        // replaced: offered in the list, never chosen for the person.
        candidates.AddRange(generations.Where(generation => generation.Held)
            .Concat(generations.Where(generation => !generation.Held && !generation.BeforeRestore))
            .Select(generation => Path.Combine(directory, RecoveryGenerations.DirectoryName, generation.Name)));
        Rejected? unusable = null;
        foreach (var checkpoint in candidates.Where(File.Exists)) {
            try {
                RestoreFrom(directory, checkpoint);
                RecoveryGenerations.Release(directory);
                return;
            } catch (Rejected rejected) when (rejected.Rejection is RecoveryCheckpointUnusable { Reason: StorageFailure.Damaged }) {
                unusable = rejected;
            }
        }
        throw unusable ?? new Rejected(new RecoveryCheckpointUnusable(StorageFailure.Unavailable));
    }

    /// Replaces the file in `directory` with the dated copy named `generation`,
    /// as `Restore` does with the standalone checkpoint, keeping the file as it
    /// is now first. Throws `Rejected`.
    public static void Restore(string directory, string generation) {
        ArgumentException.ThrowIfNullOrWhiteSpace(directory);
        ArgumentException.ThrowIfNullOrWhiteSpace(generation);
        string checkpoint = RecoveryGenerations.PathOf(directory, generation)
            ?? throw new Rejected(new RecoveryCheckpointUnusable(StorageFailure.Unavailable));
        RestorableJournal(checkpoint);
        KeepBeforeRestore(directory);
        RestoreFrom(directory, checkpoint);
        RecoveryGenerations.Release(directory);
    }

    /// Keeps the file in `directory` as it is now, WAL included, as a dated
    /// copy marked as taken before a restore, when every part of it decodes.
    /// A file that does not decode is kept by the restore itself, in its
    /// `Recovery-` directory, and is not offered in the list.
    private static void KeepBeforeRestore(string directory) {
        string path = Path.Combine(directory, FileName);
        if (!File.Exists(path)) return;
        RecoveryGenerations.Counts counts;
        try {
            if (Validate(path) is not { Session.Session: { } session }) return;
            counts = RecoveryGenerations.Counts.Of(session);
        } catch (Exception error) when (error is Rejected or StorageException or IOException or UnauthorizedAccessException) {
            return;
        }
        string temporary = TemporaryPath(directory);
        try {
            bool standalone = !File.Exists(path + SidecarSuffixes[0]);
            string source = standalone ? new Uri(path).AbsoluteUri + "?immutable=1" : path;
            using (var current = SqliteConnection.Open(source, Sqlite.OpenReadOnly | Sqlite.OpenUri)) current.Backup(temporary);
            var now = DateTimeOffset.UtcNow;
            RecoveryGenerations.Install(directory, temporary, now, counts, beforeRestore: true);
            RecoveryGenerations.Prune(directory, now);
        } catch (Exception error) when (error is StorageException or IOException or UnauthorizedAccessException) {
            // The restore still keeps the file in its `Recovery-` directory.
        } finally {
            foreach (var file in SidecarSuffixes.Select(suffix => temporary + suffix).Prepend(temporary)) File.Delete(file);
        }
    }

    private static void RestoreFrom(string directory, string checkpoint) {
        string path = Path.Combine(directory, FileName);
        string candidate = Path.Combine(directory, Guid.NewGuid().ToString("D").ToUpperInvariant() + TemporaryExtension);
        try {
            if (!File.Exists(checkpoint)) throw new Rejected(new RecoveryCheckpointUnusable(StorageFailure.Unavailable));
            var journal = RestorableJournal(checkpoint);
            File.Copy(checkpoint, candidate);
            using (var copy = SqliteConnection.Open(candidate, Sqlite.OpenReadWrite)) {
                copy.RequireFullSync();
                copy.Write(StoragePart.Journal.Name, journal.Recovered(Guid.NewGuid()).Read());
            }
            string preserved = Path.Combine(directory, PreservedDirectoryPrefix + Guid.NewGuid().ToString("D").ToUpperInvariant());
            CreateDirectory(preserved);
            foreach (var file in WithSidecars(path).Where(File.Exists))
                File.Copy(file, Path.Combine(preserved, Path.GetFileName(file)));
            File.WriteAllText(path + RestoreMarkerSuffix, preserved);
            RequestCloudRecovery(path);
            foreach (var sidecar in WithSidecars(path).Skip(1)) File.Delete(sidecar);
            File.Move(candidate, path, overwrite: true);
            File.Delete(path + RestoreMarkerSuffix);
        } catch (StorageException error) {
            throw new Rejected(new RecoveryCheckpointUnusable(error.Reason));
        } catch (IOException) {
            throw new Rejected(new RecoveryCheckpointUnusable(StorageFailure.Unavailable));
        } catch (UnauthorizedAccessException) {
            throw new Rejected(new RecoveryCheckpointUnusable(StorageFailure.ReadOnly));
        } finally {
            foreach (var file in WithSidecars(candidate).Append(candidate + RollbackJournalSuffix)) File.Delete(file);
        }
    }

    /// The journal of a checkpoint this build wrote whose every part decodes.
    private static NativeSyncJournal RestorableJournal(string checkpoint) {
        try {
            var validated = Validate(checkpoint);
            if (validated is { Session: { Session: not null, Journal: { } journal } }) {
                journal.EnsureMaterialized();
                return journal;
            }
        } catch (Exception error) when (error is Rejected || StoredSession.IsUndecodable(error)) {
            // A checkpoint no build could have written is as unusable as a damaged one.
        }
        throw new Rejected(new RecoveryCheckpointUnusable(StorageFailure.Damaged));
    }

    #endregion

    #region Actions - Lifetime

    /// Saves any revision still pending, then closes the file.
    public void Dispose() {
        lock (queue) {
            if (stopping) return;
            stopping = true;
            Monitor.Pulse(queue);
        }
        worker.Join();
        Announce(WriteBehind() is Saved saved ? saved : null);
        Announce(WriteDeviceBehind());
        WriteRemovedBehind();
        lock (writing) {
            try {
                EnsurePendingRecoverySavedLocked();
            } catch (Exception error) when (error is StorageException or IOException or UnauthorizedAccessException) {
                // Closing still disposes the connection cleanly if recovery fails.
            }
            closed = true;
            connection.Dispose();
        }
    }

    #endregion
}
