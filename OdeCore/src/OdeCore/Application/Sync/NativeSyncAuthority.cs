using OdeCore.Contracts;
using OdeCore.Domain;

namespace OdeCore.Application;

/// The sync component of a native session. It accepts journals one
/// transaction at a time and stages the session's accepted revisions itself:
/// the session hands it each revision with how that revision stages, and the
/// transport hears `SyncJournalChanged` once the journal holds it. The cloud
/// transport reaches it only through the session's `CloudSyncIntent`s and
/// queries.
///
/// A transaction begins holding no lock, or holding the lock the host's
/// intents take, which an intent saved with its journal holds while it waits
/// for one. So the thread that holds a transaction never waits for that lock:
/// a merge takes the lock before its transaction, and the session gate after.
public sealed class NativeSyncAuthority {
    #region Variables

    private readonly SyncStager stager;
    private NativeSyncJournal journal;
    private NativeSyncTransaction? pending;
    private bool stagingEnabled = true;
    private bool deferredLaunch;
    private bool deferredEdits;
    private Dictionary<string, SyncDeletionReason>? deferredRemovals;
    internal NativeSessionAuthority? Session { get; set; }
    /// The journal this authority accepted last.
    internal NativeSyncJournal Snapshot { get { lock (NativeSessionAuthority.Gate) return journal; } }
    /// How many records the journal holds waiting to upload, which is none
    /// while its session is a disposable seed, as `AnnounceStaged` tells it.
    internal int PendingUploads {
        get {
            lock (NativeSessionAuthority.Gate) return PendingUploadsHeld;
        }
    }
    /// `PendingUploads` for a caller that holds the lock.
    private int PendingUploadsHeld => Session?.IsDisposableSeed == true ? 0 : journal.PendingCount;

    #endregion

    #region Constructors

    public NativeSyncAuthority(NativeSyncJournal initial) {
        journal = initial;
        stager = new(this);
    }

    #endregion

    #region Actions - Transactions

    /// A merge, replacement or overwrite stages the session itself, so the
    /// stages still queued have nothing left to add. Answers the request it
    /// replaced.
    internal SyncStager.Request? Supersede() {
        lock (NativeSessionAuthority.Gate) return SupersedeWithDeferredLocked();
    }

    /// Starts a transaction the cloud transport asked for once the one in
    /// progress completes. The caller holds no lock but, for a merge, the one
    /// the host's intents take: waiting releases the gate.
    internal NativeSyncTransaction BeginTransaction() => Begin(sequence: null);

    /// Starts a transaction once the one in progress completes. The caller
    /// holds no lock but, maybe, the one the host's intents take.
    private NativeSyncTransaction Begin(ulong? sequence) {
        lock (NativeSessionAuthority.Gate) {
            while (pending is not null) Monitor.Wait(NativeSessionAuthority.Gate);
            var value = new NativeSyncTransaction(this, sequence, journal);
            pending = value;
            return value;
        }
    }

    /// The journal once no transaction is in progress, which a merge computes
    /// from without beginning one. The caller holds the gate, which waiting
    /// releases.
    internal NativeSyncJournal Settled() {
        while (pending is not null) Monitor.Wait(NativeSessionAuthority.Gate);
        return journal;
    }

    /// Queues again the stage a merge superseded and never committed.
    internal void Requeue(SyncStager.Request? replaced) => stager.Requeue(replaced);

    /// Throws when this thread holds the transaction in progress, before it
    /// waits for the lock the host's intents take: an intent holds that lock
    /// while it waits for the transaction. Only builds with cross-checks look.
    [System.Diagnostics.Conditional("ODE_CROSS_CHECKS")]
    internal void RequireNoTransactionHeldHere() {
        lock (NativeSessionAuthority.Gate) {
            if (pending is { } held && held.ThreadId == Environment.CurrentManagedThreadId)
                throw new System.Diagnostics.UnreachableException(
                    "A thread that holds a sync transaction waits for the lock an intent holds while it waits for that transaction.");
        }
    }

    internal bool Seal(NativeSyncTransaction value) {
        lock (NativeSessionAuthority.Gate) {
            RequirePending(value);
            if (value.Sequence is { } sequence && !stager.IsCurrent(sequence)) return false;
            value.IsSealed = true;
            return true;
        }
    }

    internal void Commit(NativeSyncTransaction value) {
        lock (NativeSessionAuthority.Gate) {
            RequirePending(value);
            if (!value.IsSealed) throw new InvalidOperationException("A sync transaction commits only once it is sealed.");
            journal = value.Journal;
            pending = null;
            Monitor.PulseAll(NativeSessionAuthority.Gate);
        }
    }

    internal void Cancel(NativeSyncTransaction value) {
        lock (NativeSessionAuthority.Gate) {
            RequirePending(value);
            pending = null;
            Monitor.PulseAll(NativeSessionAuthority.Gate);
        }
        stager.Requeue(value.Superseded);
    }

    private void RequirePending(NativeSyncTransaction value) {
        if (!ReferenceEquals(pending, value)) throw new InvalidOperationException("Only the pending sync transaction completes.");
    }

    #endregion

    #region Actions - Staging

    /// Enables or disables sync journal staging. While disabled, edits do not
    /// rebuild or write the journal, and any explicit deletions or retention
    /// removals are recorded so the journal catches up completely once
    /// staging turns back on.
    internal void SetStagingEnabled(bool enabled) {
        bool requestTurn = false;
        lock (NativeSessionAuthority.Gate) {
            if (stagingEnabled == enabled) return;
            stagingEnabled = enabled;
            if (!enabled) {
                if (stager.SupersedeLocked() is { } replaced) {
                    deferredEdits = true;
                    RecordRemovalsLocked(replaced.Removals);
                }
                return;
            }
            if (!deferredLaunch && !deferredEdits) return;
            if (Session is not { IsReleased: false } session) return;
            var current = session.AcceptedSession;
            var onlyLaunch = !deferredEdits;
            var removals = TakeDeferredRemovalsLocked();
            deferredLaunch = false;
            deferredEdits = false;
            if (current.DisposableSeedMarker is not null) return;
            var reason = onlyLaunch ? SyncDeletionReason.Retention : SyncDeletionReason.Superseded;
            requestTurn = stager.QueueCatchUpLocked(current, reason, SyncRemovals.From(removals));
        }
        if (requestTurn) RequestTurn();
    }

    /// Queues the initial launch stage for `attached`, or defers it when
    /// staging is currently disabled.
    internal void QueueLaunch(SessionState attached) {
        bool requestTurn = false;
        lock (NativeSessionAuthority.Gate) {
            if (!stagingEnabled) {
                deferredLaunch = true;
                return;
            }
            requestTurn = stager.QueueLocked(attached, attached, SyncStaging.Launch);
        }
        if (requestTurn) RequestTurn();
    }

    /// Queues `next`, a revision the session accepted in place of `previous`,
    /// to stage as `staging` says on the worker, or records deferred changes
    /// when staging is disabled.
    internal void Queue(SessionState previous, SessionState next, SyncStaging staging) {
        bool requestTurn = false;
        lock (NativeSessionAuthority.Gate) {
            if (!stagingEnabled) {
                deferredEdits = true;
                if (staging.Reason != SyncDeletionReason.Superseded) {
                    RecordRemovedRecordsLocked(previous, next, staging.Reason);
                }
                return;
            }
            requestTurn = stager.QueueLocked(previous, next, staging);
        }
        if (requestTurn) RequestTurn();
    }

    /// Records an edit saved without staging because staging was disabled, or
    /// queues an immediate stage if staging became enabled before the save
    /// finished.
    internal void NoteSkippedSave(SessionState previous, SessionState next, SyncDeletionReason reason) {
        bool requestTurn = false;
        lock (NativeSessionAuthority.Gate) {
            if (!stagingEnabled) {
                deferredEdits = true;
                if (reason != SyncDeletionReason.Superseded) {
                    RecordRemovedRecordsLocked(previous, next, reason);
                }
                return;
            }
            requestTurn = stager.QueueLocked(previous, next, new SyncStaging(reason, SyncUrgency.Immediate));
        }
        if (requestTurn) RequestTurn();
    }

    /// Stages `session`, a revision about to be saved in place of `previous`,
    /// for `reason`, replacing whatever is queued; a record a queued edit
    /// removed keeps that edit's reason. Returns null when staging is disabled.
    /// Answers the sealed transaction the revision's reservation saves and
    /// publishes; disposing it uncommitted queues the replaced stage again.
    /// Throws `Rejected` naming why it cannot stage.
    internal NativeSyncTransaction? StageWithSave(SessionState previous, SessionState session, SyncDeletionReason reason) {
        SyncStager.Request? replaced;
        lock (NativeSessionAuthority.Gate) {
            if (!stagingEnabled) return null;
            replaced = SupersedeWithDeferredLocked();
        }
        var value = Begin(sequence: null);
        value.Superseded = replaced;
        try {
            var removals = (replaced?.Removals ?? SyncRemovals.None).Adding(new(previous, session, reason));
            value.Stage(session, reason, removals.Reasons(reason), StoredSessionCodec.Seconds(DateTimeOffset.UtcNow));
            _ = value.Seal();
            return value;
        } catch (Exception error) {
            value.Dispose();
            throw new Rejected(new SyncStagingRefused(Failure(error)));
        }
    }

    private SyncStager.Request? SupersedeWithDeferredLocked() {
        var replaced = stager.SupersedeLocked();
        if (deferredRemovals is { Count: > 0 } && Session is { IsReleased: false } owner) {
            var precomputed = SyncRemovals.From(TakeDeferredRemovalsLocked());
            var now = DateTimeOffset.UtcNow;
            replaced = replaced is null
                ? new(owner.AcceptedSession, SyncDeletionReason.Superseded, precomputed, now, 0, 0, TimeSpan.Zero, now)
                : replaced with { Removals = precomputed.Joining(replaced.Removals) };
        }
        deferredLaunch = false;
        deferredEdits = false;
        return replaced;
    }

    private void RecordRemovalsLocked(SyncRemovals removals) {
        if (removals.Precomputed is { } precomputed) {
            deferredRemovals ??= new(StringComparer.Ordinal);
            foreach (var (name, reason) in precomputed) {
                if (reason != SyncDeletionReason.Superseded) deferredRemovals[name] = reason;
            }
        }
        foreach (var edit in removals.Edits) {
            if (edit.Reason != SyncDeletionReason.Superseded) {
                RecordRemovedRecordsLocked(edit.Previous, edit.Next, edit.Reason);
            }
        }
    }

    private void RecordRemovedRecordsLocked(SessionState previous, SessionState next, SyncDeletionReason reason) {
        foreach (var name in SyncRemovals.Removed(previous, next)) {
            deferredRemovals ??= new(StringComparer.Ordinal);
            deferredRemovals[name] = reason;
        }
    }

    private Dictionary<string, SyncDeletionReason>? TakeDeferredRemovalsLocked() {
        var taken = deferredRemovals;
        deferredRemovals = null;
        return taken;
    }

    /// Stages one queued request on the worker. Answers false when a newer
    /// stage replaced it, which then settles in its place.
    internal bool StageQueued(SyncStager.Request request) {
        NativeSyncTransaction value;
        try {
            value = Begin(request.Sequence);
        } catch (Exception error) {
            Announce(workspace => new SyncStagingFailed(workspace, Failure(error)));
            return true;
        }
        try {
            value.Stage(request.Session, request.Reason, request.Removals.Reasons(request.Reason),
                StoredSessionCodec.Seconds(DateTimeOffset.UtcNow));
            if (!value.Seal()) {
                value.Dispose();
                return false;
            }
            value.CommitDurably();
        } catch (Exception error) {
            value.Dispose();
            Announce(workspace => new SyncStagingFailed(workspace, Failure(error)));
            return true;
        }
        return true;
    }

    /// Tells the transport what the journal holds now: how many records, and
    /// how many of them wait to upload, which is none while its session is a
    /// disposable seed. Called with no lock held, or holding the lock the host's
    /// intents take.
    internal void AnnounceStaged() {
        int pendingRecords, records;
        lock (NativeSessionAuthority.Gate) (pendingRecords, records) = (PendingUploadsHeld, journal.RecordCount);
        Announce(workspace => new SyncJournalChanged(workspace, pendingRecords, records));
    }

    /// Returns once every stage requested before the call has committed or
    /// failed, without waiting for the host's turn or a coalescing delay.
    public void Flush() => stager.Flush();

    /// Stages whatever is still queued, then stops staging.
    public void Stop() => stager.Stop();

    /// The host of the session's device finished a turn.
    internal void TurnEnded() => stager.TurnEnded();

    /// Asks the host of the session's device for a turn, after which the
    /// stages queued in this one start. Called with no lock held.
    internal void RequestTurn() => Session?.RequestTurn();

    private void Announce(Func<Guid, Change> change) => Session?.Announce(change);

    /// Why a stage failed, for the transport and the person.
    private static SyncStagingFailure Failure(Exception error) => error switch {
        StorageException => SyncStagingFailure.NotSaved,
        BrowserRuleException { Rule.StagingFailure: { } failure } => failure,
        _ => SyncStagingFailure.InvalidSession
    };

    #endregion
}
