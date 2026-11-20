import Foundation

/// Tells the core what each page played once the person has played it long
/// enough to be worth going back to, so history remembers it with the page's
/// place and the Command Bar can offer to continue it.
///
/// Time counts only while the media plays and either has sound or was
/// started or controlled by the person on the page since it loaded, and only
/// while the engine itself sees the page play media, so a page that merely
/// says it plays counts nothing. The time belongs to one piece of media: a
/// new address, title or length starts it again. Media shorter than
/// `minimumLength` is never remembered.
///
/// It saves when the counted time reaches `minimumPlayingTime`, again at
/// most every `saveInterval` while it plays, when it pauses, when the session
/// moves on to other media and when the session ends, as when the tab
/// closes. Each page writes at most once every `writeInterval`; the latest
/// state that waited is written once its time is up, so a page that toggles
/// playing writes no more often. It never asks a page to seek or play.
@MainActor
final class BrowserMediaPlaybackMemory {
    // MARK: - Types

    /// What tells one piece of media a session plays from the next: its
    /// address, title and length in whole seconds, each once the page gives
    /// it. A value appearing is learning it; a different one is other media.
    private struct Piece: Equatable {
        var location: String?
        var title: String?
        var seconds: Int?

        init(_ snapshot: BrowserMediaSessionSnapshot) {
            location = snapshot.location
            title = snapshot.title
            seconds = snapshot.position.map { Int($0.duration.rounded()) }
        }

        /// Whether `next` names other media than this one.
        func differs(from next: Piece) -> Bool {
            func differ<Value: Equatable>(_ known: Value?, _ given: Value?) -> Bool {
                guard let known, let given else { return false }
                return known != given
            }
            return differ(location, next.location) || differ(title, next.title) || differ(seconds, next.seconds)
        }

        /// This piece with what `next` gives that it did not know.
        func learning(_ next: Piece) -> Piece {
            var learned = self
            learned.location = next.location ?? location
            learned.title = next.title ?? title
            learned.seconds = next.seconds ?? seconds
            return learned
        }
    }

    /// One piece of one session, as what waits to be written is kept by.
    private struct WaitingKey: Hashable {
        let session: BrowserMediaSessionID
        let generation: Int
    }

    private struct Followed {
        var piece: Piece
        var generation: Int
        var latest: BrowserMediaSessionSnapshot
        /// The persistent workspace whose history keeps what the tab plays,
        /// as it was while the tab was open; nil for a tab whose history
        /// keeps nothing. Read while the tab is open, since a closed tab has
        /// left its Space by the time its session ends.
        var workspaceID: UUID?
        /// How long the piece has counted, up to `countingSince`.
        var counted: TimeInterval = 0
        /// When it last started counting, while it counts.
        var countingSince: Date?
        var lastSaved: Date?
    }

    // MARK: - Static Variables

    /// How long media counts before history remembers what played.
    static let minimumPlayingTime: TimeInterval = 30
    /// The shortest media history remembers.
    static let minimumLength: TimeInterval = 60
    /// The least time between two saves of one playing piece.
    static let saveInterval: TimeInterval = 30
    /// The least time between two writes of one page.
    static let writeInterval: TimeInterval = 5

    // MARK: - Variables

    private var followed: [BrowserMediaSessionID: Followed] = [:]
    private var waiting: [WaitingKey: RememberMediaPlayback] = [:]
    /// When each page last wrote, while that was less than `writeInterval` ago.
    private var lastWrites: [BrowserMediaSessionID: Date] = [:]
    private var generations = 0
    /// The persistent workspace a session's tab belongs to, or nil for a tab
    /// whose history keeps nothing, as a private or Blank Window's.
    private let workspace: (BrowserTabRuntimeAssignment) -> UUID?
    private let remember: (RememberMediaPlayback) -> Void
    private let tickInterval: Duration
    /// Whether the engine itself sees the page of a session's tab play media;
    /// nil where it cannot say, which leaves the page's word standing.
    var enginePlays: (BrowserTabRuntimeAssignment) -> Bool? = { _ in nil }
    private var following: Task<Void, Never>?
    private var ticking: Task<Void, Never>?
    private var writing: Task<Void, Never>?

    var isTicking: Bool { ticking != nil }

    // MARK: - Initializers

    init(
        tickInterval: Duration = .seconds(5),
        workspace: @escaping (BrowserTabRuntimeAssignment) -> UUID?,
        remember: @escaping (RememberMediaPlayback) -> Void
    ) {
        self.tickInterval = tickInterval
        self.workspace = workspace
        self.remember = remember
    }

    /// Follows `store`'s sessions, and checks every few seconds while one
    /// counts, until `stop`.
    func start(following store: BrowserMediaSessionStore) {
        guard following == nil else { return }
        following = Task { [weak self] in
            for await sessions in store.sessionEvents() {
                self?.observe(sessions, at: .now)
            }
        }
        reconcileTicking()
    }

    func stop() {
        following?.cancel()
        ticking?.cancel()
        writing?.cancel()
        following = nil
        ticking = nil
        writing = nil
    }

    /// The persistent workspace that keeps what `owner`'s tab plays, or nil
    /// for one whose history keeps nothing.
    func workspace(of owner: BrowserTabRuntimeAssignment) -> UUID? {
        workspace(owner)
    }

    // MARK: - Actions - Following

    /// Takes in what the store publishes at `date`, or only the time when
    /// `sessions` is nil, and saves and writes what is due.
    func observe(_ sessions: [BrowserMediaSessionSnapshot]?, at date: Date) {
        if let sessions {
            let current = Set(sessions.map(\.id))
            for (id, ended) in followed where !current.contains(id) {
                var ended = ended
                settle(&ended, at: date)
                save(ended, at: date)
                followed[id] = nil
            }
            for snapshot in sessions { follow(snapshot, at: date) }
        }
        for (id, entry) in followed where entry.countingSince != nil {
            var entry = entry
            settle(&entry, at: date)
            entry.countingSince = counts(entry.latest) ? date : nil
            if entry.latest.playbackState == .playing,
                entry.lastSaved.map({ date.timeIntervalSince($0) >= Self.saveInterval }) ?? true,
                save(entry, at: date)
            {
                entry.lastSaved = date
            }
            followed[id] = entry
        }
        reconcileTicking()
        write(at: date)
    }

    private func reconcileTicking() {
        let hasCountingSession = following != nil && followed.values.contains { $0.countingSince != nil }
        if hasCountingSession {
            guard ticking == nil else { return }
            let interval = tickInterval
            ticking = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: interval)
                    guard let self, !Task.isCancelled else { return }
                    self.observe(nil, at: .now)
                }
            }
        } else {
            ticking?.cancel()
            ticking = nil
        }
    }

    /// Takes in one session's report: other media starts counting again
    /// after what played before is saved as it stood, and a pause saves.
    private func follow(_ snapshot: BrowserMediaSessionSnapshot, at date: Date) {
        let piece = Piece(snapshot)
        var entry: Followed
        if var known = followed[snapshot.id] {
            settle(&known, at: date)
            if known.piece.differs(from: piece) {
                save(known, at: date)
                entry = started(piece, snapshot)
            } else {
                let paused = known.latest.playbackState == .playing && snapshot.playbackState != .playing
                known.piece = known.piece.learning(piece)
                known.latest = snapshot
                known.workspaceID = workspace(snapshot.owner) ?? known.workspaceID
                if paused, save(known, at: date) { known.lastSaved = date }
                entry = known
            }
        } else {
            entry = started(piece, snapshot)
        }
        entry.countingSince = counts(snapshot) ? date : nil
        followed[snapshot.id] = entry
    }

    private func started(_ piece: Piece, _ snapshot: BrowserMediaSessionSnapshot) -> Followed {
        generations += 1
        return Followed(piece: piece, generation: generations, latest: snapshot, workspaceID: workspace(snapshot.owner))
    }

    /// Whether time counts for what `snapshot` reports: playing, with sound
    /// or started or controlled by the person, while the engine sees media.
    private func counts(_ snapshot: BrowserMediaSessionSnapshot) -> Bool {
        snapshot.playbackState == .playing && (snapshot.isAudible || snapshot.isEngaged == true)
            && enginePlays(snapshot.owner) != false
    }

    /// Counts the time `entry` has counted since it last started, up to `date`.
    private func settle(_ entry: inout Followed, at date: Date) {
        guard let since = entry.countingSince else { return }
        entry.counted += max(0, date.timeIntervalSince(since))
        entry.countingSince = date
    }

    /// Keeps `entry`'s latest state to write, when it counted long enough
    /// and is long enough itself; false when it is not one to keep.
    @discardableResult
    private func save(_ entry: Followed, at date: Date) -> Bool {
        let snapshot = entry.latest
        guard entry.counted >= Self.minimumPlayingTime, let location = snapshot.location,
            let position = snapshot.position, position.duration >= Self.minimumLength,
            let workspaceID = entry.workspaceID
        else { return false }
        waiting[WaitingKey(session: snapshot.id, generation: entry.generation)] = RememberMediaPlayback(
            workspaceID: workspaceID, spaceID: snapshot.owner.spaceID, tabID: snapshot.owner.tabID, url: location,
            title: snapshot.title, artist: snapshot.artist, album: snapshot.album, isVideo: snapshot.isVideo,
            duration: position.duration, position: position.elapsed(at: date), playedAt: date)
        return true
    }

    // MARK: - Actions - Writing

    /// Writes what waits for each page whose last write was `writeInterval`
    /// or more ago, oldest first; once following, writes the rest when their
    /// time is up.
    private func write(at date: Date) {
        lastWrites = lastWrites.filter { date.timeIntervalSince($0.value) < Self.writeInterval }
        var soonest: TimeInterval?
        for (key, save) in waiting.sorted(by: { $0.value.playedAt < $1.value.playedAt }) {
            if let last = lastWrites[key.session] {
                let wait = Self.writeInterval - date.timeIntervalSince(last)
                soonest = min(soonest ?? wait, wait)
                continue
            }
            waiting[key] = nil
            remember(save)
            lastWrites[key.session] = date
        }
        if let soonest { writeLater(after: soonest) }
    }

    private func writeLater(after delay: TimeInterval) {
        guard writing == nil, following != nil else { return }
        writing = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled else { return }
            writing = nil
            write(at: .now)
        }
    }
}
