using System.Globalization;
using System.Text;

using OdeCore.Contracts;

namespace OdeCore.Application;

#region Types

/// One place of a Space's history with the time of every visit it holds,
/// oldest first, as an export writes it.
internal sealed record HistoryVisits(HistoryPlace Place, IReadOnlyList<DateTimeOffset> Visits);

#endregion

internal sealed partial class HistoryStore {
    #region Static Variables

    /// How much the search ranks a word in a title, an address and a page's
    /// text, in that order.
    private const string Weights = "10.0, 4.0, 1.0";

    #endregion

    #region Actions - Places

    /// The places of `space` last visited before `before`, or every place
    /// with none, newest first, `limit` at most, and whether more follow.
    /// `beforeUrl` continues within addresses sharing the cursor's visit time.
    public HistoryPlaces Places(Guid space, DateTimeOffset? before, int limit, string? beforeUrl = null) =>
        Places([space], before, limit, beforeUrl);

    /// The places of every Space of `spaces`, as `Places` reads one Space's,
    /// each address once, as the Space listed first holds it.
    public HistoryPlaces Places(IReadOnlyList<Guid> spaces, DateTimeOffset? before, int limit, string? beforeUrl = null) {
        ArgumentOutOfRangeException.ThrowIfNegativeOrZero(limit);
        long until = before?.ToUnixTimeMilliseconds() ?? long.MaxValue;
        int n = spaces.Count;
        return Read(statement => {
            List<HistoryPlace> places = [];
            var query = statement($"SELECT {Listed} WHERE p.space IN ({Numbered(n)}) "
                    + $"AND (p.last_visit < ?{n + 1} OR (p.last_visit = ?{n + 1} AND p.url < ?{n + 3})) "
                    + $"ORDER BY p.last_visit DESC, p.url DESC, {Order(n)} LIMIT ?{n + 2}");
            BindSpaces(query, spaces).Bind(n + 1, until).Bind(n + 2, limit + 1).Bind(n + 3, beforeUrl ?? "")
                .Rows(row => places.Add(Place(row)));
            places = Once(places);
            bool more = places.Count > limit;
            return new HistoryPlaces(more ? places[..limit] : places, more);
        });
    }

    /// The places of `space` whose title or address holds every word of
    /// `text`, the last as a word's start, best first, `limit` at most. Text
    /// of one letter, which starts too many words, finds the newest places
    /// whose title or address holds it anywhere.
    public IReadOnlyList<HistoryPlace> Matching(Guid space, string text, int limit) => Matching([space], text, limit);

    /// The places of every Space of `spaces` that `text` matches, as
    /// `Matching` reads one Space's, each address once.
    public IReadOnlyList<HistoryPlace> Matching(IReadOnlyList<Guid> spaces, string text, int limit) {
        ArgumentOutOfRangeException.ThrowIfNegativeOrZero(limit);
        int n = spaces.Count;
        if (MatchExpression(text) is not { } match) {
            string pattern = "%" + Escaped(text.Trim()) + "%";
            if (pattern == "%%") return [];
            return Read<IReadOnlyList<HistoryPlace>>(statement => {
                List<HistoryPlace> places = [];
                var query = statement($"SELECT {Listed} WHERE p.space IN ({Numbered(n)}) "
                        + $"AND (p.title LIKE ?{n + 1} ESCAPE '\\' OR p.url LIKE ?{n + 1} ESCAPE '\\') "
                        + $"ORDER BY p.last_visit DESC, p.id DESC LIMIT ?{n + 2}");
                BindSpaces(query, spaces).Bind(n + 1, pattern).Bind(n + 2, limit).Rows(row => places.Add(Place(row)));
                return Once(places);
            });
        }
        return Read<IReadOnlyList<HistoryPlace>>(statement => {
            List<HistoryPlace> places = [];
            var query = statement("SELECT p.url, p.title, p.first_visit, p.last_visit, p.visit_count, m.position, m.duration FROM page_search s "
                    + "JOIN place p ON p.id = s.rowid LEFT JOIN media m ON m.place = p.id AND m.url = p.url "
                    + $"WHERE page_search MATCH ?{n + 1} AND p.space IN ({Numbered(n)}) "
                    + $"ORDER BY bm25(page_search, {Weights}) LIMIT ?{n + 2}");
            BindSpaces(query, spaces).Bind(n + 1, match).Bind(n + 2, limit).Rows(row => places.Add(Place(row)));
            return Once(places);
        });
    }

    /// `?1` to `?count`, the parameters a statement binds the Spaces to.
    private static string Numbered(int count) => string.Join(", ", Enumerable.Range(1, count).Select(index => $"?{index}"));

    /// An order that puts the first-listed Space's row of an address first.
    private static string Order(int count) =>
        count == 1 ? "p.id DESC" : $"CASE p.space {string.Join(' ', Enumerable.Range(1, count).Select(index => $"WHEN ?{index} THEN {index}"))} END";

    private static SqliteStatement BindSpaces(SqliteStatement statement, IReadOnlyList<Guid> spaces) {
        for (int index = 0; index < spaces.Count; index++) statement.Bind(index + 1, Spelling(spaces[index]));
        return statement;
    }

    /// `places` with each address once, as it first appears.
    private static List<HistoryPlace> Once(List<HistoryPlace> places) {
        HashSet<string> seen = new(StringComparer.Ordinal);
        return [.. places.Where(place => seen.Add(place.Url))];
    }

    /// Every place of `space`, newest first, each with its visits, for an
    /// export to write as it reads them.
    public void EachWithVisits(Guid space, Action<HistoryVisits> each) {
        ArgumentNullException.ThrowIfNull(each);
        string spaceId = Spelling(space);
        Read(statement => {
            long current = 0;
            HistoryPlace? place = null;
            List<DateTimeOffset> visits = [];
            statement("SELECT p.id, p.url, p.title, p.first_visit, p.last_visit, p.visit_count, v.at FROM place p "
                    + "JOIN visit v ON v.place = p.id WHERE p.space = ? ORDER BY p.last_visit DESC, p.id DESC, v.at")
                .Bind(1, spaceId).Rows(row => {
                    long id = row.Long(0);
                    if (id != current) {
                        if (place is not null) each(new HistoryVisits(place, [.. visits]));
                        current = id;
                        place = new HistoryPlace(row.Text(1), row.Text(2), Time(row.Long(3)), Time(row.Long(4)), Count(row.Long(5)));
                        visits.Clear();
                    }
                    visits.Add(Time(row.Long(6)));
                });
            if (place is not null) each(new HistoryVisits(place, [.. visits]));
            return true;
        });
    }

    /// How many places and visits `space` keeps here.
    public (long Places, long Visits) Counts(Guid space) {
        string spaceId = Spelling(space);
        return Read(statement => (
            statement("SELECT count(*) FROM place WHERE space = ?").Bind(1, spaceId).First(row => row.Long(0), 0L),
            statement("SELECT count(*) FROM visit v JOIN place p ON p.id = v.place WHERE p.space = ?").Bind(1, spaceId)
                .First(row => row.Long(0), 0L)));
    }

    /// A listed place's columns, with where what its page played stood, from
    /// `place p` and the media its address keeps.
    private const string Listed = "p.url, p.title, p.first_visit, p.last_visit, p.visit_count, m.position, m.duration "
        + "FROM place p LEFT JOIN media m ON m.place = p.id AND m.url = p.url";

    private static HistoryPlace Place(SqliteStatement row) =>
        new(row.Text(0), row.Text(1), Time(row.Long(2)), Time(row.Long(3)), Count(row.Long(4)),
            row.IsNull(5) || row.IsNull(6) ? null : new PlayedProgress(row.Double(5), row.Double(6)));

    private static DateTimeOffset Time(long milliseconds) => DateTimeOffset.FromUnixTimeMilliseconds(milliseconds);

    private static int Count(long visits) => (int)Math.Clamp(visits, 1, int.MaxValue);

    #endregion

    #region Actions - Search text

    /// The full-text expression for `text`: each of its words in quotes, all
    /// required, the last also matching words it starts. Null when it holds
    /// no word, or only one letter, which would match most of the index.
    internal static string? MatchExpression(string text) {
        ArgumentNullException.ThrowIfNull(text);
        var words = Words(text);
        if (words.Count == 0 || words.Count == 1 && words[0].Length < 2) return null;
        var expression = new StringBuilder();
        for (int index = 0; index < words.Count; index++) {
            if (index > 0) expression.Append(' ');
            expression.Append('"').Append(words[index]).Append('"');
            if (index == words.Count - 1 && words[index].Length >= 2) expression.Append('*');
        }
        return expression.ToString();
    }

    /// The words of `text` as the index splits them: runs of letters and digits.
    internal static IReadOnlyList<string> Words(string text) {
        List<string> words = [];
        var word = new StringBuilder();
        foreach (var element in text.EnumerateRunes()) {
            if (Rune.IsLetterOrDigit(element) || Rune.GetUnicodeCategory(element) is UnicodeCategory.NonSpacingMark
                    or UnicodeCategory.SpacingCombiningMark) {
                word.Append(element.ToString());
                continue;
            }
            if (word.Length > 0) words.Add(word.ToString());
            word.Clear();
        }
        if (word.Length > 0) words.Add(word.ToString());
        return words;
    }

    #endregion
}
