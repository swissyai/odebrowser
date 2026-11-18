import Foundation

/// Tells the core what each page played once it has played for long enough
/// to be worth going back to, so history remembers it with the page's place
/// and the Command Bar can offer to continue it. It counts only time spent
/// playing, saves when that reaches `minimumPlayingTime`, again at most every
/// `saveInterval` while it plays, when it pauses and when its session ends,
/// as when the tab closes. It never asks a page to seek or play.
@MainActor
final class BrowserMediaPlaybackMemory {
    // MARK: - Types

    private struct Followed {
        var latest: BrowserMediaSessionSnapshot
        /// How long the session has played, up to `playingSince`.
        var played: TimeInterval = 0
        /// When it last started playing, while it plays.
        var playingSince: Date?
        var lastSaved: Date?
    }

    // MARK: - Static Variables

    /// How long a page plays before history remembers what it played.
    static let minimumPlayingTime: TimeInterval = 30
    /// The least time between two saves of one playing page.
    static let saveInterval: TimeInterval = 30

    // MARK: - Variables

    private var followed: [BrowserMediaSessionID: Followed] = [:]
    /// The persistent workspace a session's tab belongs to, or nil for one
    /// whose history keeps nothing, as a private window's.
    private let workspace: (BrowserTabRuntimeAssignment) -> UUID?
    private let remember: (RememberMediaPlayback) -> Void
    private var following: Task<Void, Never>?
    private var ticking: Task<Void, Never>?

    // MARK: - Initializers

    init(
        workspace: @escaping (BrowserTabRuntimeAssignment) -> UUID?,
        remember: @escaping (RememberMediaPlayback) -> Void
    ) {
        self.workspace = workspace
        self.remember = remember
    }

    /// Follows `store`'s sessions, and checks every few seconds while one
    /// plays, until `stop`.
    func start(following store: BrowserMediaSessionStore) {
        guard following == nil else { return }
        following = Task { [weak self] in
            for await sessions in store.sessionEvents() {
                self?.observe(sessions, at: .now)
            }
        }
        ticking = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                self?.observe(nil, at: .now)
            }
        }
    }

    func stop() {
        following?.cancel()
        ticking?.cancel()
        following = nil
        ticking = nil
    }

    // MARK: - Actions - Following

    /// Takes in what the store publishes at `date`, or only the time when
    /// `sessions` is nil, and saves what is due.
    func observe(_ sessions: [BrowserMediaSessionSnapshot]?, at date: Date) {
        if let sessions {
            let current = Set(sessions.map(\.id))
            for (id, ended) in followed where !current.contains(id) {
                var ended = ended
                settle(&ended, at: date)
                if ended.played >= Self.minimumPlayingTime { save(ended, at: date) }
                followed[id] = nil
            }
            for snapshot in sessions {
                var entry = followed[snapshot.id] ?? Followed(latest: snapshot)
                let wasPlaying = entry.playingSince != nil
                settle(&entry, at: date)
                entry.latest = snapshot
                entry.playingSince = snapshot.playbackState == .playing ? date : nil
                if wasPlaying, entry.playingSince == nil, entry.played >= Self.minimumPlayingTime {
                    save(entry, at: date)
                    entry.lastSaved = date
                }
                followed[snapshot.id] = entry
            }
        }
        for (id, entry) in followed where entry.playingSince != nil {
            var entry = entry
            settle(&entry, at: date)
            entry.playingSince = date
            if entry.played >= Self.minimumPlayingTime,
                entry.lastSaved.map({ date.timeIntervalSince($0) >= Self.saveInterval }) ?? true
            {
                save(entry, at: date)
                entry.lastSaved = date
            }
            followed[id] = entry
        }
    }

    /// Counts the time `entry` has played since it last started, up to `date`.
    private func settle(_ entry: inout Followed, at date: Date) {
        guard let since = entry.playingSince else { return }
        entry.played += max(0, date.timeIntervalSince(since))
        entry.playingSince = date
    }

    private func save(_ entry: Followed, at date: Date) {
        let snapshot = entry.latest
        guard let location = snapshot.location, let position = snapshot.position, position.duration > 0,
            let workspaceID = workspace(snapshot.owner)
        else { return }
        remember(
            RememberMediaPlayback(
                workspaceID: workspaceID, spaceID: snapshot.owner.spaceID, url: location, title: snapshot.title,
                artist: snapshot.artist, album: snapshot.album, isVideo: snapshot.isVideo, duration: position.duration,
                position: position.elapsed(at: date), playedAt: date))
    }
}
