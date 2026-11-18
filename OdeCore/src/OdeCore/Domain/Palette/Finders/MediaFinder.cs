using System.Globalization;
using System.Text;

using OdeCore.Application;
using OdeCore.Contracts;

namespace OdeCore.Domain;

/// What text asks of what pages played, when it plainly asks to go back to
/// it: one of the phrases below, or "continue" or "resume" followed by words
/// that name something history remembers playing, by its title, its show or
/// artist, its album or its site. `Kind` is true for watching, false for
/// listening and null for either; `Words` are the words that must name it,
/// none for a phrase that asks for whatever played last.
internal sealed record MediaRequest(bool? Kind, IReadOnlyList<string> Words) {
    #region Static Variables

    /// The phrases that ask for what played last, each with the kind it asks
    /// for. Text is compared in lower case, with apostrophes, closing
    /// punctuation and repeated spaces dropped.
    public static readonly IReadOnlyDictionary<string, bool?> Phrases = new Dictionary<string, bool?>(StringComparer.Ordinal) {
        ["continue watching"] = true,
        ["keep watching"] = true,
        ["resume watching"] = true,
        ["what was i watching"] = true,
        ["play the show ive been watching"] = true,
        ["play the show i was watching"] = true,
        ["play what i was watching"] = true,
        ["play what ive been watching"] = true,
        ["continue my show"] = true,
        ["resume my show"] = true,
        ["continue listening"] = false,
        ["keep listening"] = false,
        ["resume listening"] = false,
        ["what was i listening to"] = false,
        ["resume my podcast"] = false,
        ["continue my podcast"] = false,
        ["play my podcast"] = false,
        ["resume my audiobook"] = false,
        ["continue my audiobook"] = false,
        ["continue playing"] = null,
        ["resume playing"] = null,
        ["what was i playing"] = null,
    };

    /// The words that start a request naming what to go back to.
    private static readonly string[] Verbs = ["continue", "resume"];

    /// A word after the verb that names the kind and is not part of the name.
    private static readonly IReadOnlyDictionary<string, bool?> KindWords = new Dictionary<string, bool?>(StringComparer.Ordinal) {
        ["watching"] = true,
        ["listening"] = false,
        ["playing"] = null,
        ["to"] = null,
    };

    /// Words that name nothing on their own.
    private static readonly HashSet<string> Filler = new(StringComparer.Ordinal) { "my", "the", "a", "an", "on", "to", "show", "episode" };

    #endregion

    #region Actions - Reading

    /// What `text` asks for, or null for text that does not plainly ask to go
    /// back to what played.
    public static MediaRequest? Of(string text) {
        string said = Said(text);
        if (Phrases.TryGetValue(said, out var kind)) return new(kind, []);
        string[] words = said.Split(' ', StringSplitOptions.RemoveEmptyEntries);
        if (words.Length < 2 || !Verbs.Contains(words[0])) return null;
        bool? named = null;
        int start = 1;
        if (KindWords.TryGetValue(words[1], out var asked)) {
            named = asked;
            start = 2;
        }
        string[] naming = [.. words.Skip(start).Where(word => !Filler.Contains(word))];
        return naming.Length == 0 ? null : new(named, naming);
    }

    /// Whether `media` is what this request asks for: of the kind it names,
    /// when both are known, and named by every word it gives, each the start
    /// of a word of its title, show or artist, album, page title or site.
    public bool Asks(PlayedMedia media) {
        if (Kind is { } kind && media.IsVideo is { } video && video != kind) return false;
        if (Words.Count == 0) return true;
        var named = string.Join(' ', [media.Title ?? "", media.Artist ?? "", media.Album ?? "", media.PageTitle, Site(media.Url) ?? ""]);
        string[] names = Said(named).Split(' ', StringSplitOptions.RemoveEmptyEntries);
        return Words.All(word => names.Any(name => name.StartsWith(word, StringComparison.Ordinal)));
    }

    /// The host without its leading `www.`, with its dots as spaces, so "netflix"
    /// names netflix.com.
    internal static string? Site(string url) =>
        Uri.TryCreate(url, UriKind.Absolute, out var uri) && uri.Host.Length > 0 ? HistoryStore.Site(url).Replace('.', ' ') : null;

    /// `text` in lower case without accents, apostrophes or punctuation, its
    /// words separated by one space.
    internal static string Said(string text) {
        var said = new StringBuilder(text.Length);
        foreach (char letter in text.Normalize(NormalizationForm.FormD).ToLowerInvariant()) {
            var category = CharUnicodeInfo.GetUnicodeCategory(letter);
            if (category == UnicodeCategory.NonSpacingMark || letter is '\'' or '’' or '‘') continue;
            said.Append(char.IsLetterOrDigit(letter) ? letter : ' ');
        }
        return string.Join(' ', said.ToString().Split(' ', StringSplitOptions.RemoveEmptyEntries));
    }

    #endregion
}

/// What history remembers pages played, for text that plainly asks to go
/// back to it: up to three, last played first, leaving out what played to
/// within its last twentieth. A page still open in a tab switches to that
/// tab; another opens its address, where the site picks up where it left
/// off. Ode only remembers the address; it never seeks or plays a page.
internal sealed class MediaFinder : PaletteFinder {
    #region Static Variables

    /// The most rows the finder offers.
    public const int MaximumRows = 3;

    /// How much of the whole may have played before the media counts as
    /// finished.
    public const double FinishedFraction = 0.95;

    /// How many remembered pages it reads to find its rows.
    private const int Scan = 20;

    /// Where the newest row's score starts, above every match, so the rows
    /// rank last played first.
    private const int Score = 100_000;

    #endregion

    #region Variables

    protected override bool MayLead => true;

    #endregion

    #region Actions - Finding

    internal override IEnumerable<PaletteCandidate> Find(PaletteContext context, PaletteSource source, PaletteQuery query,
        PaletteSuggestions question, bool narrowed) {
        if (context.Space is not { } space || MediaRequest.Of(query.Text) is not { } request) yield break;
        int index = 0;
        foreach (var media in context.PlayedMedia().Where(media => media.Fraction <= FinishedFraction && request.Asks(media))
            .Take(MaximumRows)) {
            var open = space.Tabs.FirstOrDefault(tab => tab.Id != context.ShownTabId && tab.Url is { } url
                && new WebAddress(url).Normalized == media.Url);
            string title = Title(media), subtitle = Subtitle(media, context.Now, context.Zone);
            var row = (open is null
                ? PaletteRow.Of(PaletteRowKind.History, title, subtitle, symbol: Symbol(media), address: media.Url)
                : PaletteRow.Of(PaletteRowKind.Tab, title, subtitle, symbol: Symbol(media), tab: open.Id)) with { ContinuesMedia = true };
            yield return new PaletteCandidate(row, source, Score - index++, PaletteMemory.Place(media.Url), MayLead: true);
        }
    }

    #endregion

    #region Actions - Wording

    /// "Continue" and the media's name, or what was being done when the page
    /// named nothing.
    internal static string Title(PlayedMedia media) => media.Title is { } title ? $"Continue {title}"
        : media.IsVideo switch { true => "Continue watching", false => "Continue listening", null => "Continue playing" };

    /// The site, then how far in it stands for named media, or when it last
    /// played for media the page named nothing for.
    internal static string Subtitle(PlayedMedia media, DateTimeOffset now, TimeZoneInfo zone) {
        string site = SiteName(media);
        if (media.Title is null) return $"{site} · {When(media.PlayedAt, now, zone)}";
        int minutes = (int)Math.Max(1, Math.Round(media.Duration / 60));
        int stood = (int)Math.Min(minutes, Math.Floor(media.Position / 60));
        return $"{site} · {stood} of {minutes} min";
    }

    /// The page's title when it is not the media's own name, else the site's
    /// first name, as Netflix for netflix.com.
    internal static string SiteName(PlayedMedia media) {
        string page = media.PageTitle.Trim();
        if (page.Length > 0 && (media.Title is null || !page.Contains(media.Title, StringComparison.OrdinalIgnoreCase))) return page;
        if (!Uri.TryCreate(media.Url, UriKind.Absolute, out var uri) || uri.Host.Length == 0) return media.Url;
        string host = HistoryStore.Site(media.Url);
        if (Uri.CheckHostName(host) is UriHostNameType.IPv4 or UriHostNameType.IPv6) return host;
        string[] labels = host.Split('.');
        string name = labels.Length >= 2 ? labels[^2] : labels[0];
        return name.Length == 0 ? host : char.ToUpperInvariant(name[0]) + name[1..];
    }

    /// Today, yesterday, so many days ago within a week, else the date.
    internal static string When(DateTimeOffset at, DateTimeOffset now, TimeZoneInfo zone) {
        var played = TimeZoneInfo.ConvertTime(at, zone).Date;
        int days = (int)(TimeZoneInfo.ConvertTime(now, zone).Date - played).TotalDays;
        return days switch {
            <= 0 => "today",
            1 => "yesterday",
            < 7 => $"{days} days ago",
            _ => played.ToString("MMM d", CultureInfo.InvariantCulture),
        };
    }

    private static string Symbol(PlayedMedia media) => media.IsVideo == false ? "headphones" : "play.rectangle";

    #endregion
}
