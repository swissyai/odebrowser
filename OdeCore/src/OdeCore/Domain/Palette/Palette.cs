using OdeCore.Application;
using OdeCore.Contracts;

namespace OdeCore.Domain;

#region Types

/// A row the palette ranked, with its score, the kind of result it is, the
/// page it leads to, whether it may lead the palette as its best match, and
/// what breaks a tie with a row that scores alike.
internal sealed record PaletteCandidate(PaletteRow Row, PaletteSource Source, int Score, string? Place, bool MayLead,
    PaletteOrder? Order = null);

#endregion

/// A window's command palette over the Space it shows: what it offers for
/// typed text and in what order. Each kind of result finds and scores its own
/// rows; the palette keeps one row per place, lets the first lead rule that
/// names a row lead, so Return runs it, follows with the address or search
/// for the text, names the search providers the text starts to name, which
/// the platform shows as chips Tab enters, then shows every kind under its
/// header in the person's order, or blended into one list, with suggestions
/// last. It reads only immutable records, so it answers without holding the
/// core's lock. Without a Space it may read, as a locked one, the palette
/// offers only the address or search, the commands and the other Spaces.
public sealed partial class Palette {
    #region Static Variables

    /// The longest text the palette asks suggestions for or offers as one.
    private const int MaximumSuggestionLength = 256;

    /// The most search providers the palette offers as chips for one word.
    private const int MaximumMatchingProviders = 8;

    /// The most history rows one host contributes unless the person narrowed
    /// the palette to history.
    private const int HistoryRowsPerHost = 3;

    #endregion

    #region Variables

    private readonly PaletteContext context;

    private PalettePreferences Preferences => context.Preferences;

    #endregion

    #region Constructors

    /// The palette of a window that shows `space`, or none the palette may
    /// read, and `shownTabId` there, in a private workspace or not, whose
    /// default engine opens internal pages or not, under the device's
    /// `app` preferences and its search `catalog`, with what the Space's
    /// `memory` holds, offering the workspace's other `spaces`, at `now` in
    /// `zone`, the device's own time zone unless one is named, reading
    /// measurement words in `measurement`, US customary unless one is named.
    public Palette(SpaceState? space, Guid? shownTabId, bool isPrivate, bool allowsInternalPages, AppPreferences app,
        SearchCatalog catalog, PaletteMemory memory, IReadOnlyList<SpaceState> spaces, DateTimeOffset now, TimeZoneInfo? zone = null,
        MeasurementSystem? measurement = null, IReadOnlySet<Guid>? lockedSpaces = null, IReadOnlySet<Guid>? protectedTabs = null)
        : this(space, shownTabId, isPrivate, allowsInternalPages, app, catalog, memory, spaces, now, zone, measurement,
            playedMedia: null, playing: null, lockedSpaces: lockedSpaces, protectedTabs: protectedTabs) { }

    /// The palette as above, offering to go back to what `playedMedia` reads
    /// the Space played, where the tabs `playing` play media now, knowing
    /// which other Spaces are locked and which tabs hold protected live state.
    internal Palette(SpaceState? space, Guid? shownTabId, bool isPrivate, bool allowsInternalPages, AppPreferences app,
        SearchCatalog catalog, PaletteMemory memory, IReadOnlyList<SpaceState> spaces, DateTimeOffset now, TimeZoneInfo? zone,
        MeasurementSystem? measurement, Func<IReadOnlyList<PlayedMedia>>? playedMedia, IReadOnlySet<Guid>? playing = null,
        IReadOnlySet<Guid>? lockedSpaces = null, IReadOnlySet<Guid>? protectedTabs = null) {
        ArgumentNullException.ThrowIfNull(app);
        ArgumentNullException.ThrowIfNull(catalog);
        ArgumentNullException.ThrowIfNull(memory);
        ArgumentNullException.ThrowIfNull(spaces);
        context = new(space, shownTabId, isPrivate, allowsInternalPages, app.Palette, catalog, memory, spaces, now, zone, measurement,
            playedMedia, playing, lockedSpaces, protectedTabs);
    }

    #endregion

    #region Actions - Answering

    /// What the palette offers for `question`: narrowed to a search provider
    /// or a scope when the person entered one or names one in the palette's
    /// notation, the resting rows before anything is typed, and otherwise
    /// every kind it ranks, each row with what of its title the text marks.
    public PaletteAnswer Answer(PaletteSuggestions question) {
        ArgumentNullException.ThrowIfNull(question);
        ArgumentNullException.ThrowIfNull(question.Text);
        var query = new PaletteQuery(question.Text);
        if (question.Provider is { } provider) return Emphasized(ProviderSearching(provider, query, question), query);
        if (question.Scope is { } scope) return Emphasized(Scoped(scope, query, question), query);
        if (PaletteNotation.Entry(context, question.Text) is { } entry) return Entered(entry, question);
        // Never turn an explicit private request into a web search when scope
        // suggestions have been turned off.
        if (!Preferences.Offers(PaletteSource.Scopes)) {
            string input = question.Text.TrimStart();
            if (StripPrivateKeyword(input, PaletteScope.Local.Keyword) is { } localRemainder)
                return LocalScoped(new PaletteQuery(localRemainder), question);
            if (StripPrivateKeyword(input, PaletteScope.Extract.Keyword) is { } extractRemainder)
                return LocalIntent.ExtractScopeAnswer(context, new PaletteQuery(extractRemainder));
        }
        return query.IsEmpty ? Resting(question) : Emphasized(Typed(query, question), query);
    }

    private static string? StripPrivateKeyword(string input, string keyword) =>
        input.StartsWith(keyword, StringComparison.OrdinalIgnoreCase)
            && (input.Length == keyword.Length || char.IsWhiteSpace(input[keyword.Length]))
            ? input[keyword.Length..].TrimStart() : null;

    /// `answer` with what of each row's title `query` marks, as its kind
    /// asks; nothing is marked before anything is typed.
    private static PaletteAnswer Emphasized(PaletteAnswer answer, PaletteQuery query) =>
        query.IsEmpty ? answer : answer with {
            Groups = [.. answer.Groups.Select(group => group.Rows.Any(row => row.Kind.Emphasis is not null)
                ? group with {
                    Rows = [.. group.Rows.Select(row => TitleEmphasis.Of(row, query) is { } marked ? row with { Emphasis = marked } : row)]
                }
                : group)],
        };

    /// What the palette offers once it enters what the text names in its
    /// notation, for the text that followed, with the entry the platform
    /// makes.
    private PaletteAnswer Entered(PaletteEntry entry, PaletteSuggestions question) =>
        Answer(question with { Text = entry.Text, Provider = entry.Provider, Scope = entry.Scope, Remote = [], Pasteboard = null })
            with { Entry = entry };

    /// The one search the provider the person entered runs for what was
    /// typed, then the suggestions fetched from the provider, each a search
    /// with it, where it offers them; before anything is typed, its site's
    /// front page, so Return still goes somewhere.
    private PaletteAnswer ProviderSearching(SearchProvider entered, PaletteQuery query, PaletteSuggestions question) {
        if (context.Catalog.Named(entered.Name) is not { } provider) return Answered([]);
        if (query.IsEmpty)
            return provider.Home is { } home
                ? Answered([new(PaletteSection.Intent, [PaletteRow.Of(PaletteRowKind.OpenAddress, $"Open {provider.Title}",
                    home.TrimEnd('/'), provider: provider, address: home)])])
                : Answered([]);
        var row = PaletteRow.Of(PaletteRowKind.Search, query.Text, provider.Kind.RowTitle(provider.Title), provider: provider,
            address: provider.Search(query.Text), topResult: TopResult.Address(provider, context.Catalog, query.Text));
        List<PaletteGroup> groups = [new(PaletteSection.Intent, [row])];
        var suggestions = Suggestions(question.Text, question.Remote, [row], provider);
        if (suggestions.Count > 0) groups.Add(new(PaletteSection.SearchSuggestions, suggestions));
        return new(groups, null, ProviderSuggestionAddress(provider, query.Text), null, null, [], null);
    }

    /// Everything of the scope's kind that matches, or all of it before
    /// anything is typed, without a cap below the scope's own. The `@local`
    /// and `@extract` scopes run strictly private with zero remote lookups or
    /// habit learning.
    private PaletteAnswer Scoped(PaletteScope scope, PaletteQuery query, PaletteSuggestions question) {
        if (scope == PaletteScope.Local) return LocalScoped(query, question);
        if (scope == PaletteScope.Extract) return LocalIntent.ExtractScopeAnswer(context, query);
        var section = scope.Source.Section;
        var rows = scope.Source.Candidates(context, query, question, narrowed: true)
            .Order(PaletteOrder.Comparer).Take(section.ScopedLimit).Select(ranked => ranked.Row).ToList();
        return Answered(rows.Count == 0 ? [] : [new(section, rows)]);
    }

    private PaletteAnswer LocalScoped(PaletteQuery query, PaletteSuggestions question) {
        if (query.IsEmpty) return LocalIntent.PrivateScopeRestingAnswer(context);
        if (LocalIntent.Answer(context, query) is { } localIntent) return localIntent;
        PaletteSource[] localSources = [PaletteSource.OpenTabs, PaletteSource.Saved, PaletteSource.History,
            PaletteSource.ArchivedTabs, PaletteSource.Spaces];
        List<PaletteCandidate> ranked = [.. localSources.Where(Preferences.Offers)
            .SelectMany(source => source.Candidates(context, query, question, narrowed: false))];
        ranked = LocalIntent.MergeSemanticMatches(context, ranked, question.SemanticMatches);
        var rows = ranked.Order(PaletteOrder.Comparer).Take(PaletteSection.Results.Limit).Select(entry => entry.Row).ToList();
        if (rows.Count == 0) return LocalIntent.PrivateScopeEmptyAnswer(context, query);
        return new([new(PaletteSection.Results, rows)], Completion: null, SuggestionAddress: null, OfferedSearch: null,
            OfferedScope: null, MatchingProviders: [], Entry: null, DefinitionTerm: null, WebLookup: null,
            TranslationLookup: null, GenerativeLookup: null, KeepsQueryPrivate: true);
    }

    /// Before anything is typed: the rows offered above every section, then
    /// each kind's resting rows where the person ordered it, so the first of
    /// them holds the row Return runs.
    private PaletteAnswer Resting(PaletteSuggestions question) {
        List<PaletteGroup> groups = [];
        var offers = PaletteSource.All.Where(Preferences.Offers).SelectMany(source => source.RestingOffers(context, question)).ToList();
        if (offers.Count > 0) groups.Add(new(PaletteSection.Intent, offers));
        foreach (var source in Preferences.OrderedSections.Where(Preferences.Offers)) {
            var rows = source.RestingRows(context, question);
            if (rows.Count > 0 && source.RestingSection is { } section) groups.Add(new(section, rows));
        }
        return Answered(groups);
    }

    /// Typed text: the best match, the address or search, what played that
    /// the text names but may not lead, the offers Tab
    /// enters, the cards with Ode's own row for the text when it does not
    /// lead, after what the device works out and before what it looks up,
    /// and every kind ranked, with a completion and suggestions.
    private PaletteAnswer Typed(PaletteQuery query, PaletteSuggestions question) {
        if (LocalIntent.Answer(context, query) is { } localIntent) return localIntent;
        var habit = Preferences.LearnsChoices ? context.Memory.Habit(query.Text, context.Now) : null;
        var completion = ActiveCompletion(question, habit);
        var found = Intents(query);
        var intent = found.FirstOrDefault();
        var translation = TranslationFor(query, intent);
        string localText = Preferences.Offers(PaletteSource.AskOde) ? GenerativeAnswerLookup.Input(query.Text) : query.Text;
        var (local, ranked) = (LocalAnswer.Of(context, localText), Rank(query, question, intent));
        var lead = LeadingRow(translation,
            new(query, local, completion, question.AllowsCompletion ? habit : null, ranked, question.AllowsCompletion, question));
        if (lead is not null) ranked.RemoveAll(entry => entry.Row with { Reason = lead.Row.Reason } == lead.Row);
        List<PaletteGroup> groups = [];
        AddLeadAndIntentGroups(groups, query, question, found, lead, ranked);
        var matching = MatchingProviders(query);
        var offered = matching.Count == 0
            ? null : new SearchOffer(matching[0], matching[0].HasShortcut(PaletteNotation.Provider.Word(query.Text)));
        var generative = GenerativeFor(query, intent, lead, local, translation);
        var cards = Cards(local, query, question, intent, lead, translation, generative);
        bool hasCard = cards.Count > 0;
        cards = WithOdeRowCard(cards, query, local, lead, translation, ranked);
        if (cards.Count > 0) groups.Add(new(PaletteSection.Card, cards));
        var shown = groups.SelectMany(group => group.Rows).Concat(ranked.Select(entry => entry.Row)).ToList();
        groups.AddRange(Preferences.Layout.GroupsByKind ? Sections(ranked) : Blended(ranked));
        AddSuggestions(groups, question, shown, KeepsQueryPrivate(query.Text));
        var answer = new PaletteAnswer(groups,
            completion is null ? null : new(question.Text, completion.Text[question.Text.Length..], Accepted(completion)),
            null, offered, PaletteScope.Offered(Preferences, query.Text), matching, null);
        return WithLookups(answer, query, intent, lead, local, hasCard, translation, generative);
    }

    private AddressMatch? ActiveCompletion(PaletteSuggestions question, PaletteDestination? habit) {
        var completion = Completion(question);
        return completion is not null && habit is not null && habit != PaletteDestination.Address(completion.Opens)
            ? null : completion;
    }

    private void AddLeadAndIntentGroups(List<PaletteGroup> groups, PaletteQuery query, PaletteSuggestions question,
        IReadOnlyList<PaletteRow> found, PaletteCandidate? lead, List<PaletteCandidate> ranked) {
        List<PaletteRow> intents = [];
        if (lead is not null && Preferences.ShowsTopHit) groups.Add(new(PaletteSection.TopHit, [lead.Row]));
        else if (lead is not null) intents.Add(lead.Row);
        intents.AddRange(found.Where(row => row.Address != lead?.Row.Address));
        intents.AddRange(ContinuingBelow(ranked, lead));
        foreach (var offer in PaletteSource.All.Where(Preferences.Offers).SelectMany(source => source.Offers(context, query, question)))
            if (offer.Address is null || offer.Address != lead?.Row.Address && intents.All(kept => kept.Address != offer.Address))
                intents.Add(offer);
        if (intents.Count > 0) groups.Add(new(PaletteSection.Intent, intents));
    }

    private IReadOnlyList<PaletteRow> WithOdeRowCard(IReadOnlyList<PaletteRow> cards, PaletteQuery query, LocalAnswer local,
        PaletteCandidate? lead, PaletteTranslationLookup? translation, List<PaletteCandidate> ranked) {
        if (OdeRowBelow(query, local, lead, translation, ranked) is not { } own) return cards;
        if (own.Kind != PaletteRowKind.Answer) ranked.RemoveAll(entry => ReferenceEquals(entry.Row, own));
        return cards.Any(WorkedOut) ? [.. cards, own] : [own, .. cards];
    }

    private static PaletteAnswer Answered(IReadOnlyList<PaletteGroup> groups) => new(groups, null, null, null, null, [], null);

    #endregion

    #region Actions - Ranking

    /// Every row the offered kinds find for `query`, best first and one per
    /// place: a page open in a tab is that tab, a kept tab beats history, two
    /// tabs at one place show once, and the address the text opens is never
    /// repeated as history. History and archived rows that share a host and
    /// a core title with another row show once, as the strongest, and a host
    /// contributes at most `HistoryRowsPerHost` history rows. `intent` is the
    /// first row the text runs, whose address the text opens or searches.
    private List<PaletteCandidate> Rank(PaletteQuery query, PaletteSuggestions question, PaletteRow? intent) {
        List<PaletteCandidate> found = [.. PaletteSource.All.Where(Preferences.Offers)
            .SelectMany(source => source.Candidates(context, query, question, narrowed: false))];
        var claimed = ClaimedPlaces(intent);
        // A row going back to what a tab plays switches to that tab, so the
        // tab claiming its place keeps it.
        found.RemoveAll(entry => entry.Source == PaletteSource.History && entry.Place is { } place && claimed.Contains(place)
            && !(entry.Row.ContinuesMedia && entry.Row.TabId is not null));
        WithoutMediaForAddress(found, intent);
        return DeduplicateRanked(found);
    }

    private HashSet<string> ClaimedPlaces(PaletteRow? intent) {
        var claimed = new HashSet<string>(StringComparer.Ordinal);
        if (intent?.Address is { } opened && PaletteMemory.Place(opened) is { } intentPlace) claimed.Add(intentPlace);
        if (context.Space is { } space)
            foreach (var tab in space.Tabs)
                if (PlaceText.Of(tab).Place is { } place) claimed.Add(place);
        return claimed;
    }

    private List<PaletteCandidate> DeduplicateRanked(List<PaletteCandidate> found) {
        List<PaletteCandidate> ranked = [];
        var places = new HashSet<string>(StringComparer.Ordinal);
        var duplicates = new HashSet<string>(StringComparer.Ordinal);
        var hosts = new Dictionary<string, int>(StringComparer.Ordinal);
        foreach (var entry in found.OrderBy(Tier).ThenBy(entry => entry, PaletteOrder.Comparer)) {
            if (entry.Place is { } place && !places.Add(place)) continue;
            bool collapses = entry.Source == PaletteSource.History || entry.Source == PaletteSource.ArchivedTabs;
            if (entry.Order?.Duplicate is { } duplicate && !duplicates.Add(duplicate) && collapses) continue;
            if (ExceedsHistoryHostLimit(entry, hosts)) continue;
            ranked.Add(entry);
        }
        return ranked;
    }

    private static bool ExceedsHistoryHostLimit(PaletteCandidate entry, Dictionary<string, int> hosts) {
        if (entry.Source != PaletteSource.History || entry.Order?.Host is not { } host) return false;
        int shown = hosts.GetValueOrDefault(host);
        if (shown >= HistoryRowsPerHost) return true;
        hosts[host] = shown + 1;
        return false;
    }

    /// `found` without rows going back to what played when the text opens
    /// an address, which never asks to go back.
    private static void WithoutMediaForAddress(List<PaletteCandidate> found, PaletteRow? intent) {
        if (intent?.Kind == PaletteRowKind.OpenAddress) found.RemoveAll(entry => entry.Row.ContinuesMedia);
    }

    /// The rows going back to what played, taken from `ranked` to show
    /// directly under the search, when none of them leads; none when one
    /// leads, which keeps the rest ranked.
    private static List<PaletteRow> ContinuingBelow(List<PaletteCandidate> ranked, PaletteCandidate? lead) {
        if (lead?.Row.ContinuesMedia == true) return [];
        List<PaletteRow> below = [.. ranked.Where(entry => entry.Row.ContinuesMedia).Select(entry => entry.Row)];
        ranked.RemoveAll(entry => entry.Row.ContinuesMedia);
        return below;
    }

    /// Which of two rows at one place stays: a row going back to what played,
    /// then an open tab, then a kept tab, then anything else.
    private static int Tier(PaletteCandidate entry) =>
        entry.Row.ContinuesMedia ? -1 : entry.Row.TabId is null ? 2 : entry.Source == PaletteSource.OpenTabs ? 0 : 1;

    /// The search providers the text names or starts to name while it is one
    /// word, with or without the provider notation's sign, closest first and
    /// at most `MaximumMatchingProviders`; none once a space shows the text
    /// is not a provider's name.
    private IReadOnlyList<SearchProvider> MatchingProviders(PaletteQuery query) =>
        context.Space is not null && (Preferences.SearchesSitesWithTab || Preferences.ProviderSpaceTrigger.IsEnabled)
            && !query.Text.Any(char.IsWhiteSpace)
            ? [.. context.Catalog.Matching(PaletteNotation.Provider.Word(query.Text)).Take(MaximumMatchingProviders)] : [];

    #endregion

    #region Actions - Layout

    /// Each kind under its own header in the person's order, each capped.
    private IEnumerable<PaletteGroup> Sections(IReadOnlyList<PaletteCandidate> ranked) {
        foreach (var source in Preferences.OrderedSections.Where(Preferences.Offers)) {
            if (source == PaletteSource.Suggestions) continue;
            var rows = ranked.Where(entry => entry.Source.Section == source.Section)
                .Order(PaletteOrder.Comparer).Take(Preferences.Limit(source)).Select(entry => entry.Row).ToList();
            if (rows.Count > 0) yield return new(source.Section, rows);
        }
    }

    /// Every kind in one list, best first, with no more of a kind than its
    /// own section would show.
    private IEnumerable<PaletteGroup> Blended(IReadOnlyList<PaletteCandidate> ranked) {
        var rows = ranked.GroupBy(entry => entry.Source)
            .SelectMany(kind => kind.Order(PaletteOrder.Comparer).Take(Preferences.Limit(kind.Key)))
            .Order(PaletteOrder.Comparer).Take(PaletteSection.Results.Limit)
            .Select(entry => entry.Row).ToList();
        if (rows.Count > 0) yield return new(PaletteSection.Results, rows);
    }

    #endregion
}
