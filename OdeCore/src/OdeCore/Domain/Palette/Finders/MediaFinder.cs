using System.Globalization;
using System.Runtime.CompilerServices;
using System.Text;

using OdeCore.Application;
using OdeCore.Contracts;

namespace OdeCore.Domain;

#region Types

/// How text asks to go back to what played: with a phrase that names
/// nothing, as "continue watching"; by saying what it was doing and naming
/// it, as "continue watching lupin"; or with "continue" or "resume" and a
/// name alone, as "continue lupin".
internal enum MediaAsking {
    Phrase,
    Stated,
    Bare,
}

/// How well something remembered answers a request: not at all, well
/// enough to show directly under the search, or well enough to lead.
internal enum MediaMatch {
    None,
    Below,
    Leads,
}

#endregion

/// What text asks of what pages played, when it plainly asks to go back to
/// it. Text that holds an address-like word, one with a `.`, `/` or `:`
/// before its end, asks nothing, so "resume.com" and "continue.dev" open or
/// search as typed; punctuation that ends a word is dropped, so "continue
/// mr. robot" still asks. `Kind` is true for watching, false for listening
/// and null for either; `Words` are the words that must name it, none for a
/// phrase, without the small words and the words that only name a kind;
/// `Verb` is the word a bare request starts with.
internal sealed record MediaRequest(MediaAsking Asking, bool? Kind, IReadOnlyList<string> Words, string? Verb) {
    #region Static Variables

    /// The words that start a request naming what to go back to.
    private static readonly string[] Verbs = ["continue", "resume"];

    /// The word that starts a request only when what was being done follows.
    private const string Keep = "keep";

    /// What was being done, said after the verb, with the kind it names.
    private static readonly IReadOnlyDictionary<string, bool?> Doing = new Dictionary<string, bool?>(StringComparer.Ordinal) {
        ["watching"] = true,
        ["listening"] = false,
        ["playing"] = null,
    };

    /// Words that name a kind of media rather than the media, with the kind.
    internal static readonly IReadOnlyDictionary<string, bool> KindWords = new Dictionary<string, bool>(StringComparer.Ordinal) {
        ["podcast"] = false,
        ["audiobook"] = false,
        ["album"] = false,
        ["song"] = false,
        ["music"] = false,
        ["video"] = true,
        ["movie"] = true,
        ["film"] = true,
        ["series"] = true,
        ["show"] = true,
        ["episode"] = true,
    };

    /// Words too small to name anything: never a naming word, and never one
    /// of the words a name is counted by.
    internal static readonly HashSet<string> Small = new(StringComparer.Ordinal) {
        "a", "an", "the", "of", "to", "in", "on", "for", "and", "or", "with", "my", "your", "our", "how", "what", "is", "are", "was",
        "it", "its", "i", "im", "ive", "me", "you", "we", "at", "by", "from",
    };

    /// The fewest letters a last word needs to name something by its start:
    /// when what was being done is said, and when it is not.
    private const int StatedPrefix = 2, BarePrefix = 3;

    /// The phrases that ask for what played last, each with the kind it asks
    /// for. Text is compared in lower case, with apostrophes, closing
    /// punctuation and repeated spaces dropped.
    public static readonly IReadOnlyDictionary<string, bool?> Phrases = Phrased();

    #endregion

    #region Actions - Reading

    /// What `text` asks for, or null for text that does not plainly ask to go
    /// back to what played.
    public static MediaRequest? Of(string text) {
        string[] typed = text.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);
        if (typed.Length < 2 || typed.Any(IsAddressLike)) return null;
        string said = Said(text);
        if (Phrases.TryGetValue(said, out var phrased)) return new(MediaAsking.Phrase, phrased, [], null);
        string[] words = said.Split(' ', StringSplitOptions.RemoveEmptyEntries);
        return words.Length < 2 ? null : Named(words);
    }

    /// What `words` ask for when they start with a verb, or with "keep" and
    /// what was being done, and name something; else null. Saying what was
    /// being done, or naming a kind of media, as "resume my podcast
    /// hardcore", states the request.
    private static MediaRequest? Named(string[] words) {
        bool? doing = null;
        bool stated = (Verbs.Contains(words[0]) || words[0] == Keep) && Doing.TryGetValue(words[1], out doing);
        if (!stated && !Verbs.Contains(words[0])) return null;
        if (Naming(words.Skip(stated ? 2 : 1), doing) is not { Naming.Count: > 0 } named) return null;
        stated |= named.Kinded;
        return new(stated ? MediaAsking.Stated : MediaAsking.Bare, named.Kind, named.Naming, stated ? null : words[0]);
    }

    /// The naming words among `words`, without small words and the words
    /// that name a kind, with the kind those and `kind` name and whether a
    /// word named one; null when two kinds disagree.
    private static (List<string> Naming, bool? Kind, bool Kinded)? Naming(IEnumerable<string> words, bool? kind) {
        List<string> naming = [];
        bool kinded = false;
        foreach (string word in words) {
            if (Small.Contains(word)) continue;
            if (!KindWords.TryGetValue(word, out bool named)) naming.Add(word);
            else if (kind is { } asked && asked != named) return null;
            else (kind, kinded) = (named, true);
        }
        return (naming, kind, kinded);
    }

    /// Which of the words name a site, where `sites` are the names of the
    /// sites the Space's history holds: each word that is one of them.
    public bool[] SiteWords(IReadOnlySet<string> sites) => [.. Words.Select(sites.Contains)];

    /// How well `media` answers this request, where `sited` tells which of
    /// its words name a site, as `SiteWords` reads them. Words that all name
    /// sites match only the site's name, so a page titled after a site is
    /// never taken for it; otherwise every word matches the title, show or
    /// artist, album or page title, and a word that names a site may match
    /// the site's name instead. Media of the other kind, where both are
    /// known, never answers. A phrase is answered by all the rest. A stated
    /// request leads with media named by every word whole, the last perhaps
    /// by its first two letters or more, and nothing else. A bare request
    /// leads with media one of whose names, or whose site when every word
    /// names a site, is named by every word whole, the words covering more
    /// than half of that name's words that are not small, unless that name
    /// holds the verb typed, as "Continue Your Spanish" does; media named by
    /// every word some other way, or by the start of the last word from
    /// three letters, shows under the search.
    public MediaMatch Match(PlayedMedia media, bool[] sited) {
        if (Kind is { } kind && media.IsVideo is { } video && video != kind) return MediaMatch.None;
        if (Asking == MediaAsking.Phrase) return MediaMatch.Leads;
        var names = MediaNames.Of(media);
        bool sitesOnly = sited.All(site => site);
        if (Named(names, sited, sitesOnly) is not { } whole) return MediaMatch.None;
        if (Asking == MediaAsking.Stated) return MediaMatch.Leads;
        return whole && (sitesOnly ? names.Sited : names.Names).Any(Leads) ? MediaMatch.Leads : MediaMatch.Below;
    }

    /// Whether every word names `names` whole, each among the names it may
    /// match; false when the last word only starts one, from the letters the
    /// request needs; null when a word names none.
    private bool? Named(MediaNames names, bool[] sited, bool sitesOnly) {
        int letters = Asking == MediaAsking.Stated ? StatedPrefix : BarePrefix;
        bool whole = true;
        for (int index = 0; index < Words.Count; index++) {
            string word = Words[index];
            var fields = sitesOnly ? names.Sited : sited[index] ? names.Everything : names.Names;
            if (MediaField.AnyHolds(fields, word)) continue;
            if (index < Words.Count - 1 || word.Length < letters || !MediaField.AnyStarts(fields, word)) return null;
            whole = false;
        }
        return whole;
    }

    /// Whether every word names `field` whole and covers more than half of its
    /// words that are not small, while the field does not hold the verb.
    private bool Leads(MediaField field) =>
        field.Significant.Length > 0 && Words.All(field.Holds) && (Verb is null || !field.Holds(Verb))
        && 2 * field.Significant.Count(Words.Contains) > field.Significant.Length;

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

    /// The words of `text` that are not small, as names are counted by.
    internal static string[] Significant(string[] words) => [.. words.Where(word => !Small.Contains(word)).Distinct(StringComparer.Ordinal)];

    /// Whether `word`, as typed, holds a `.`, `/` or `:` before the
    /// punctuation that ends it, as an address does.
    private static bool IsAddressLike(string word) {
        int end = word.Length;
        while (end > 0 && !char.IsLetterOrDigit(word[end - 1])) end--;
        return word.AsSpan(0, end).IndexOfAny('.', '/', ':') >= 0;
    }

    /// The phrases: those people say, and "continue" or "resume" with "my"
    /// or "the" and a kind of media.
    private static Dictionary<string, bool?> Phrased() {
        Dictionary<string, bool?> phrases = new(StringComparer.Ordinal) {
            ["continue watching"] = true,
            ["keep watching"] = true,
            ["resume watching"] = true,
            ["what was i watching"] = true,
            ["play the show ive been watching"] = true,
            ["play the show i was watching"] = true,
            ["play what i was watching"] = true,
            ["play what ive been watching"] = true,
            ["continue listening"] = false,
            ["keep listening"] = false,
            ["resume listening"] = false,
            ["what was i listening to"] = false,
            ["play my podcast"] = false,
            ["continue playing"] = null,
            ["resume playing"] = null,
            ["what was i playing"] = null,
        };
        foreach (string verb in Verbs)
            foreach (string owner in (string[])["my", "the"])
                foreach (string kind in (string[])["show", "podcast", "audiobook", "movie", "film", "video", "series", "episode", "album", "music"])
                    phrases[$"{verb} {owner} {kind}"] = KindWords[kind];
        return phrases;
    }

    #endregion
}

/// One name of something remembered: its words, and those that are not
/// small, each once.
internal sealed class MediaField(string[] words) {
    #region Variables

    public string[] Words { get; } = words;

    public string[] Significant { get; } = MediaRequest.Significant(words);

    #endregion

    #region Actions - Matching

    /// Whether `word` is one of the name's words.
    public bool Holds(string word) => Array.IndexOf(Words, word) >= 0;

    /// Whether `start` begins one of the name's words that are not small.
    public bool Starts(string start) => Significant.Any(word => word.StartsWith(start, StringComparison.Ordinal));

    /// Whether one of `fields` holds `word`.
    public static bool AnyHolds(IReadOnlyList<MediaField> fields, string word) {
        for (int index = 0; index < fields.Count; index++)
            if (fields[index].Holds(word)) return true;
        return false;
    }

    /// Whether `start` begins a word of one of `fields` that is not small.
    public static bool AnyStarts(IReadOnlyList<MediaField> fields, string start) {
        for (int index = 0; index < fields.Count; index++)
            if (fields[index].Starts(start)) return true;
        return false;
    }

    #endregion
}

/// The names something remembered is matched by, taken apart once per
/// record: its title, show or artist, album and page title, and its site's
/// name, the label of its host before the public suffix, as "netflix" for
/// www.netflix.com; an address by number names no site. The page title is a
/// name, never the site.
internal sealed class MediaNames {
    #region Static Variables

    private static readonly ConditionalWeakTable<PlayedMedia, MediaNames> Made = [];
    private static readonly ConditionalWeakTable<IReadOnlyList<PlayedMedia>, IReadOnlySet<string>> ReadSites = [];
    private static readonly ConditionalWeakTable<IReadOnlyList<HistoryEntryState>, IReadOnlySet<string>> VisitedSites = [];

    #endregion

    #region Variables

    /// The title, show or artist, album and page title, each that is given.
    public IReadOnlyList<MediaField> Names { get; }

    /// The site's name, alone.
    public IReadOnlyList<MediaField> Sited { get; }

    /// The names, then the site's name.
    public IReadOnlyList<MediaField> Everything { get; }

    #endregion

    #region Constructors

    private MediaNames(PlayedMedia media) {
        Names = [.. new[] { media.Title, media.Artist, media.Album, media.PageTitle }.Where(name => !string.IsNullOrWhiteSpace(name))
            .Select(name => new MediaField(Words(name!)))];
        Sited = [new MediaField(SiteName(PlaceText.Of("", media.Url)))];
        Everything = [.. Names, .. Sited];
    }

    #endregion

    #region Actions - Reading

    /// The names of `media`, made once per record.
    public static MediaNames Of(PlayedMedia media) => Made.GetValue(media, made => new(made));

    /// The names of the sites of the newest history the history rows read
    /// and of everything in `played`, each made once per list.
    public static IReadOnlySet<string> Sites(IReadOnlyList<PlayedMedia> played, IReadOnlyList<HistoryEntryState> history) {
        var visited = VisitedSites.GetValue(history, made => new HashSet<string>(
            made.Take(HistoryFinder.Scan).SelectMany(entry => SiteName(PlaceText.Of(entry))), StringComparer.Ordinal));
        var kept = ReadSites.GetValue(played, made => new HashSet<string>(made.SelectMany(media => Of(media).Sited[0].Words),
            StringComparer.Ordinal));
        return kept.IsSubsetOf(visited) ? visited : new HashSet<string>(visited.Concat(kept), StringComparer.Ordinal);
    }

    /// The words of the name of the site at `text`'s host, or none for an
    /// address by number.
    private static string[] SiteName(PlaceText text) =>
        text.HostLabels.Count == 0 || Uri.CheckHostName(text.Host.Trim('[', ']')) is UriHostNameType.IPv4 or UriHostNameType.IPv6
            ? [] : Words(text.HostLabels[^1]);

    private static string[] Words(string name) => MediaRequest.Said(name).Split(' ', StringSplitOptions.RemoveEmptyEntries);

    #endregion
}

/// A first-person temporal recall request for media played during a relative
/// time window, as "video i watched yesterday" or "pull up that funny video
/// i watched 2 days ago". Always requires explicit first-person playback
/// phrasing plus a relative time window so ordinary searches never trigger.
internal sealed record TemporalMediaRequest(HistoryTimeFilter Window, bool? Kind, IReadOnlyList<string> Hints) {
    private static readonly (string Phrase, bool? Kind)[] Markers = [
        ("i watched", true),
        ("i was watching", true),
        ("did i watch", true),
        ("was i watching", true),
        ("i listened", false),
        ("i was listening", false),
        ("did i listen", false),
        ("was i listening", false),
        ("i played", null),
        ("i was playing", null),
        ("did i play", null),
        ("was i playing", null),
    ];

    private static readonly HashSet<string> Filler = new(StringComparer.Ordinal) {
        "pull", "up", "find", "open", "show", "play", "that", "this", "did", "watched", "watching", "watch",
        "listened", "listening", "listen", "played", "playing", "play",
    };

    public static TemporalMediaRequest? Of(string text, DateTimeOffset now, TimeZoneInfo zone) {
        if (HistoryTimeFilter.Of(text, now, zone) is not { } filter) return null;
        string subject = MediaRequest.Said(filter.Subject.Text);
        if (subject.Length == 0) return null;
        string padded = $" {subject} ";
        bool? kind = null;
        bool matchedMarker = false;
        foreach (var (phrase, markerKind) in Markers) {
            if (!padded.Contains($" {phrase} ", StringComparison.Ordinal)) continue;
            matchedMarker = true;
            kind = markerKind;
            break;
        }
        if (!matchedMarker) return null;
        List<string> hints = [];
        foreach (string word in subject.Split(' ', StringSplitOptions.RemoveEmptyEntries)) {
            if (MediaRequest.Small.Contains(word) || Filler.Contains(word)) continue;
            if (MediaRequest.KindWords.TryGetValue(word, out bool namedKind)) {
                if (kind is { } existing && existing != namedKind) return null;
                kind = namedKind;
                continue;
            }
            hints.Add(word);
        }
        return new(filter, kind, hints);
    }

    public int HintMatches(PlayedMedia media) {
        if (Hints.Count == 0) return 0;
        var names = MediaNames.Of(media).Everything;
        int matched = 0;
        for (int index = 0; index < Hints.Count; index++)
            if (MediaField.AnyHolds(names, Hints[index]) || MediaField.AnyStarts(names, Hints[index])) matched++;
        return matched;
    }
}

/// What history remembers pages played, for text that plainly asks to go
/// back to it, read from the newest `Device.MediaReadLimit` remembered:
/// up to three, those that may lead first, then, for a phrase, what a tab
/// plays now, then last played first, leaving out what played to within its
/// last twentieth. A page still open
/// in a tab switches to that tab; another opens its address, where the site
/// picks up where it left off. Ode only remembers the address; it never
/// seeks or plays a page. A row that may not lead shows directly under the
/// search.
internal sealed class MediaFinder : PaletteFinder {
    #region Static Variables

    /// The most rows the finder offers.
    public const int MaximumRows = 3;

    /// How much of the whole may have played before the media counts as
    /// finished.
    public const double FinishedFraction = 0.95;

    /// Where the first row's score starts, above every match, so the rows
    /// rank in the finder's order.
    private const int Score = 100_000;

    /// The names that start a title the row then shows alone, as the request
    /// would, rather than after "Continue".
    private static readonly string[] Asking = ["continue", "resume"];

    #endregion

    #region Variables

    protected override bool MayLead => true;

    #endregion

    #region Actions - Finding

    internal override IEnumerable<PaletteCandidate> Find(PaletteContext context, PaletteSource source, PaletteQuery query,
        PaletteSuggestions question, bool narrowed) {
        if (context.Space is not { } space) yield break;
        if (MediaRequest.Of(query.Text) is { } request) {
            foreach (var candidate in FindContinuing(context, source, space, request)) yield return candidate;
            yield break;
        }
        if (TemporalMediaRequest.Of(query.Text, context.Now, context.Zone) is not { } temporal) yield break;
        var played = context.PlayedMedia();
        TabState? Open(PlayedMedia media) => space.Tabs.FirstOrDefault(tab => tab.Id != context.ShownTabId && tab.Url is { } url
            && new WebAddress(url).Normalized == media.Url);
        var found = played.Where(media => temporal.Window.Contains(media.PlayedAt)
                && (temporal.Kind is not { } kind || media.IsVideo is not { } video || video == kind))
            .OrderByDescending(temporal.HintMatches)
            .ThenByDescending(media => media.PlayedAt)
            .Take(MaximumRows);
        int index = 0;
        foreach (var media in found) {
            var open = Open(media);
            string title = media.Title ?? (media.IsVideo == false ? "Played audio" : "Watched video");
            string subtitle = $"{HistoryStore.Site(media.Url)} · {When(media.PlayedAt, context.Now, context.Zone)}";
            var row = (open is null
                ? PaletteRow.Of(PaletteRowKind.History, title, subtitle, symbol: Symbol(media), address: media.Url)
                : PaletteRow.Of(PaletteRowKind.Tab, title, subtitle, symbol: Symbol(media), tab: open.Id)) with { ContinuesMedia = true };
            yield return new PaletteCandidate(row, source, Score - index++, PaletteMemory.Place(media.Url), MayLead: true);
        }
    }

    private static IEnumerable<PaletteCandidate> FindContinuing(PaletteContext context, PaletteSource source, SpaceState space,
        MediaRequest request) {
        var played = context.PlayedMedia();
        bool[] sited = request.Asking == MediaAsking.Phrase ? [] : request.SiteWords(MediaNames.Sites(played, space.History));
        TabState? Open(PlayedMedia media) => space.Tabs.FirstOrDefault(tab => tab.Id != context.ShownTabId && tab.Url is { } url
            && new WebAddress(url).Normalized == media.Url);
        // For a phrase, what a tab plays now is the newest of all.
        bool PlaysNow(PlayedMedia media) =>
            request.Asking == MediaAsking.Phrase && Open(media) is { } tab && context.PlayingTabs.Contains(tab.Id);
        var found = played.Where(media => media.Fraction <= FinishedFraction)
            .Select(media => (Media: media, Match: request.Match(media, sited)))
            .Where(found => found.Match != MediaMatch.None)
            .OrderByDescending(found => found.Match)
            .ThenByDescending(found => PlaysNow(found.Media))
            .Take(MaximumRows);
        int index = 0;
        foreach (var (media, match) in found) {
            var open = Open(media);
            string title = Title(media), subtitle = Subtitle(media, context.Now, context.Zone);
            var row = (open is null
                ? PaletteRow.Of(PaletteRowKind.History, title, subtitle, symbol: Symbol(media), address: media.Url)
                : PaletteRow.Of(PaletteRowKind.Tab, title, subtitle, symbol: Symbol(media), tab: open.Id)) with { ContinuesMedia = true };
            yield return new PaletteCandidate(row, source, Score - index++, PaletteMemory.Place(media.Url), MayLead: match == MediaMatch.Leads);
        }
    }

    #endregion

    #region Actions - Wording

    /// "Continue" and the media's name, or the name alone when it starts
    /// with "Continue" or "Resume", or what was being done when the page
    /// named nothing.
    internal static string Title(PlayedMedia media) => media.Title is { } title
        ? Asking.Contains(MediaRequest.Said(title).Split(' ')[0]) ? title : $"Continue {title}"
        : media.IsVideo switch { true => "Continue watching", false => "Continue listening", null => "Continue playing" };

    /// The site's domain, as other rows show it, then how far in it stands
    /// for named media, or when it last played for media the page named
    /// nothing for. Never the page's title, which the page chose.
    internal static string Subtitle(PlayedMedia media, DateTimeOffset now, TimeZoneInfo zone) {
        string site = HistoryStore.Site(media.Url);
        if (media.Title is null) return $"{site} · {When(media.PlayedAt, now, zone)}";
        int minutes = (int)Math.Max(1, Math.Round(media.Duration / 60));
        int stood = (int)Math.Min(minutes, Math.Floor(media.Position / 60));
        return $"{site} · {stood} of {minutes} min";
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
