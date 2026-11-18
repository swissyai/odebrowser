using OdeCore.Contracts;

namespace OdeCore.Application;

#region Types

/// What a page played, as its place in a Space's history remembers it: the
/// name and the show or artist and album the page gave, how long it runs,
/// where it stood when it last played, when that was, and whether it was a
/// video, where that is known. `Url` and `PageTitle` are the place's.
internal sealed record PlayedMedia(string Url, string PageTitle, string? Title, string? Artist, string? Album, bool? IsVideo,
    double Duration, double Position, DateTimeOffset PlayedAt) {
    #region Actions - Reading

    /// How much of the whole has played, from 0 to 1.
    public double Fraction => Duration > 0 ? Math.Clamp(Position / Duration, 0, 1) : 0;

    #endregion
}

#endregion

internal sealed partial class HistoryStore {
    #region Variables

    /// The last media read, for the Space and limit it read, with how many
    /// changing writes it saw. Reads alone touch it, under their gate.
    private (string Space, int Limit, long Changes, IReadOnlyList<PlayedMedia> Played)? lastPlayed;

    #endregion

    #region Actions - Media

    /// Keeps what the page at `url` played in `space`, in place of what it kept
    /// for the page before, when the store holds a visit to the address: the
    /// media belongs to the place, so removing the place, its site, its visits'
    /// time range or its Space removes it too. An older report cannot replace
    /// a newer one.
    public void RememberMedia(Guid space, string url, string? title, string? artist, string? album, bool? isVideo, double duration,
        double position, DateTimeOffset playedAt) {
        string spaceId = Spelling(space);
        long time = playedAt.ToUnixTimeMilliseconds();
        Enqueue(() => {
            long place = Writing("SELECT id FROM place WHERE space = ? AND url = ?").Bind(1, spaceId).Bind(2, url)
                .First(row => row.Long(0), 0L);
            if (place == 0) return;
            long held = Writing("SELECT played_at FROM media WHERE place = ? AND url = ?").Bind(1, place).Bind(2, url)
                .First(row => row.Long(0), long.MinValue);
            if (held > time) return;
            var statement = Writing("INSERT OR REPLACE INTO media(place, url, title, artist, album, video, duration, position, played_at) "
                + "VALUES(?,?,?,?,?,?,?,?,?)").Bind(1, place).Bind(2, url).Bind(3, title).Bind(4, artist).Bind(5, album);
            if (isVideo is { } video) statement.Bind(6, video ? 1L : 0L);
            else statement.BindNull(6);
            statement.Bind(7, duration).Bind(8, position).Bind(9, time).Run();
        });
    }

    /// Forgets every page's media in every Space, as turning off remembering
    /// what was playing asks; the places and their visits stay.
    public void ForgetMedia() => Enqueue(() => Writing("DELETE FROM media").Run());

    /// The media `space` played, last played first, `limit` at most. Until a
    /// write changes the store, the same read answers again without reading
    /// the file, and a read after one keeps each record it finds unchanged,
    /// so what the Command Bar worked out from a record is kept with it.
    public IReadOnlyList<PlayedMedia> PlayedMedia(Guid space, int limit) {
        ArgumentOutOfRangeException.ThrowIfNegativeOrZero(limit);
        string spaceId = Spelling(space);
        long seen = Interlocked.Read(ref changes);
        return Read<IReadOnlyList<PlayedMedia>>(statement => {
            if (lastPlayed is { } last && last.Space == spaceId && last.Limit == limit && last.Changes == seen) return last.Played;
            Dictionary<string, PlayedMedia> kept = new(StringComparer.Ordinal);
            foreach (var media in lastPlayed?.Played ?? []) kept.TryAdd(media.Url, media);
            List<PlayedMedia> played = [];
            // A place's row is its media only while it holds the same address.
            statement("SELECT m.url, p.title, m.title, m.artist, m.album, m.video, m.duration, m.position, m.played_at FROM media m "
                    + "JOIN place p ON p.id = m.place AND p.url = m.url WHERE p.space = ? ORDER BY m.played_at DESC LIMIT ?")
                .Bind(1, spaceId).Bind(2, limit).Rows(row => {
                    var media = new PlayedMedia(row.Text(0), row.Text(1), row.IsNull(2) ? null : row.Text(2),
                        row.IsNull(3) ? null : row.Text(3), row.IsNull(4) ? null : row.Text(4), row.IsNull(5) ? null : row.Long(5) != 0,
                        row.Double(6), row.Double(7), DateTimeOffset.FromUnixTimeMilliseconds(row.Long(8)));
                    played.Add(kept.TryGetValue(media.Url, out var same) && same == media ? same : media);
                });
            lastPlayed = (spaceId, limit, seen, played);
            return played;
        });
    }

    /// Forgets the media `spaceId` last played in [`from`, `until`), with
    /// the visits of that time. Runs on the worker.
    private void ForgetMedia(string spaceId, long from, long until) =>
        Writing("DELETE FROM media WHERE played_at >= ? AND played_at < ? AND place IN (SELECT id FROM place WHERE space = ?)")
            .Bind(1, from).Bind(2, until).Bind(3, spaceId).Run();

    #endregion
}
