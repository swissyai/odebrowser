using OdeCore.Contracts;

namespace OdeCore.Domain;

#region Types

/// What deciding the palette's best match reads for typed text: the query,
/// what it asks the palette to work out itself, the address the field
/// completes, the row the person picked before for the same text, every row
/// ranked, whether the field may complete now, and the commands and
/// settings pages the platform offers.
internal sealed record PaletteLeading(PaletteQuery Query, LocalAnswer Local, AddressMatch? Completion, PaletteDestination? Habit,
    IReadOnlyList<PaletteCandidate> Ranked, bool Completes, PaletteSuggestions Question);

#endregion

/// One way a row comes to lead the palette as its best match, so Return runs
/// it. The rules are asked in order and the first that names a row leads:
/// what the text asks to go back to playing, the address the field completes, what the person picked at
/// least twice for this text, a strongly used place whose title or address
/// starts with the text, a command the text names, what a written answer
/// does when the text is one of the words its card marks to lead alone, the
/// command text made only of browser words names, a written answer to what
/// the text asks, then a settings page or command whose title the text
/// spells. Doing leads explaining: a command beats an answer about it. While
/// the field may not complete, as after the person deleted a completion, no
/// match leads, so Return runs what they typed.
internal sealed class PaletteLeadRule {
    #region Static Variables

    /// What the text plainly asks to go back to, as "continue watching" or
    /// "resume" and a show's name: the first row going back to what history
    /// remembers playing that may lead. A row named less plainly shows under
    /// the search instead, and with nothing remembered no row is offered and
    /// the search leads.
    public static readonly PaletteLeadRule ContinuedMedia = new((context, leading) =>
        leading.Completes ? leading.Ranked.Where(entry => entry.Row.ContinuesMedia && entry.MayLead).MaxBy(entry => entry.Score) : null);

    /// The address the field completes, as its open tab when the person
    /// prefers open tabs and one shows it, or, when the completion is a bare
    /// host no tab shows, as the strongest tab on that host.
    public static readonly PaletteLeadRule Completion = new((context, leading) => {
        if (!leading.Completes || leading.Completion is not { } completion) return null;
        string? place = PaletteMemory.Place(completion.Opens);
        if (context.Preferences.PrefersOpenTabs
            && (leading.Ranked.FirstOrDefault(entry => entry.Place == place && entry.Row.TabId is not null) ?? OnHost(completion, leading))
                is { } open)
            return open with { Row = open.Row with { Reason = PaletteReason.Completion } };
        string host = completion.Text.Contains("://", StringComparison.Ordinal) ? completion.Text : completion.Text.TrimEnd('/');
        return new(PaletteRow.Of(PaletteRowKind.OpenAddress, $"Open {host}", completion.Opens, address: completion.Opens,
            reason: PaletteReason.Completion), PaletteSource.History, int.MaxValue, place, MayLead: true);
    });

    /// The row the person picked at least twice for exactly this text.
    public static readonly PaletteLeadRule Habit = new((context, leading) =>
        leading.Completes && leading.Habit is { } habit && leading.Ranked.FirstOrDefault(entry => context.Destination(entry.Row) == habit)
            is { } learned && MayLead(learned.Row, leading)
            ? learned with { Row = learned.Row with { Reason = PaletteReason.Learned } }
            : null);

    /// The strongest row that may lead, once two letters are typed and the
    /// person shows a Top Hit; rows that score alike are told apart as the
    /// sections order them.
    public static readonly PaletteLeadRule StrongPlace = new((context, leading) =>
        leading.Completes && context.Preferences.ShowsTopHit && leading.Query.Text.Length >= 2
            ? leading.Ranked.Where(entry => entry.MayLead).Order(PaletteOrder.Comparer).FirstOrDefault()
            : null);

    /// The command the text names, ahead of a written answer that may only
    /// say how to run it: its whole title, enough of its title from its
    /// start, its title in words around small ones, as "close this window"
    /// names Close Window, or one of its exact imperative former names, as
    /// "split window" names Split With Next Tab and "undo split" names
    /// Separate All Tabs. Single ordinary words in former names (as "boost")
    /// stay below the search unless the word is a browser word (as "unsplit").
    /// Of several, the one whose title the text leaves fewest words of leads,
    /// so "close window" runs Close Window rather than Close Current Tab or
    /// Window.
    public static readonly PaletteLeadRule NamedCommand = new((context, leading) => {
        if (!leading.Completes) return null;
        var asked = AnswerText.Of(leading.Query.Text);
        var named = leading.Ranked
            .Select(entry => (Entry: entry, Left: entry.Row.Kind != PaletteRowKind.Command ? null
                : asked.Leaves(entry.Row.Title) ?? (SpellsTitle(leading, entry) || NamesFormerCommand(entry.Row, leading.Query.Text, asked) ? 0 : null)))
            .Where(named => named.Left is not null)
            .OrderBy(named => named.Left).ThenBy(named => named.Entry, PaletteOrder.Comparer)
            .Select(named => named.Entry).ToList();
        if (named.Count == 0 || MayLead(named[0].Row, leading)) return named.FirstOrDefault();
        // The command the text names best removes tabs or data and is not
        // named whole: another leads only when the text's words are its own
        // as typed, as "unpin tab" is Pin or Unpin Current Tab's, so "close
        // this tab" never reopens one.
        return named.Skip(1).FirstOrDefault(entry => MayLead(entry.Row, leading) && HoldsAsTyped(entry.Row.Title, leading.Query.Text));
    });

    /// What a written answer does, when the text is one word its card marks
    /// to lead alone, as "downloads" or "devtools": the command or settings
    /// page it runs, where the platform offers it, else the answer itself.
    public static readonly PaletteLeadRule MarkedName = new((context, leading) =>
        leading.Completes && AnswerCatalog.Shipped.LeadingNames.TryGetValue(leading.Query.Text, out var card) && DoesNoHarm(card, leading)
            ? ActionOf(card, leading.Question, context.Preferences) ?? (context.Preferences.Offers(PaletteSource.Answers)
                ? new(AnswerFinder.Row(card, PaletteReason.Answers), PaletteSource.Answers, int.MaxValue, Place: null, MayLead: true) : null)
            : null);

    /// The command text made only of browser words names, as "sidebar" names
    /// Show or Hide Sidebar: of the ranked commands whose titles hold every
    /// word, the one whose title leaves fewest words over, then the
    /// shortest.
    public static readonly PaletteLeadRule BrowserCommand = new((context, leading) => {
        var asked = AnswerText.Of(leading.Query.Text);
        if (!leading.Completes || !asked.HasContent || !asked.Terms.All(AnswerCatalog.Shipped.BrowserWords.Contains)) return null;
        return leading.Ranked
            .Select(entry => (Entry: entry, Title: AnswerText.Of(entry.Row.Title)))
            .Where(named => named.Entry.Row.Kind == PaletteRowKind.Command && asked.Terms.All(named.Title.Words.Contains)
                && MayLead(named.Entry.Row, leading))
            .OrderBy(named => named.Title.Terms.Count(term => !asked.Terms.Contains(term))).ThenBy(named => named.Entry.Row.Title.Length)
            .ThenBy(named => named.Entry, PaletteOrder.Comparer)
            .Select(named => named.Entry).FirstOrDefault();
    });

    /// The written answer to what the text asks, when one card answers it
    /// clearly and the text is plainly about the browser, the text asks no
    /// local numeric answer or time, which a card below the search answers,
    /// and the text is not the whole name of a row that leads by its name,
    /// such as a folder. An answer that does not lead shows below the search.
    public static readonly PaletteLeadRule Answer = new((context, leading) =>
        leading.Completes && context.Preferences.Offers(PaletteSource.Answers) && !leading.Local.AnswersOutright
            && !NamesWhole(leading) && AnswerCatalog.Shipped.Index.Lead(leading.Query.Text) is { } card && DoesNoHarm(card, leading)
            ? new(AnswerFinder.Row(card, PaletteReason.Answers), PaletteSource.Answers, int.MaxValue, Place: null, MayLead: true)
            : null);

    /// The best ranked row whose kind leads by its title, once the text,
    /// three letters or more and not an address, spells enough of that title
    /// from its start, as "appear" does Appearance; or Settings, when the text
    /// is "Preferences", its former name.
    public static readonly PaletteLeadRule TitledAction = new((context, leading) =>
        !leading.Completes ? null
        : SettingsPageFinder.IsFormerName(leading.Query.Text) ? leading.Ranked.FirstOrDefault(entry => SettingsPageFinder.IsSettings(entry.Row))
        : leading.Ranked.Where(entry => SpellsTitle(leading, entry)).Order(PaletteOrder.Comparer).FirstOrDefault());

    /// The rules, in the order the palette asks them.
    public static IReadOnlyList<PaletteLeadRule> All { get; } =
        [ContinuedMedia, Completion, Habit, StrongPlace, NamedCommand, MarkedName, BrowserCommand, Answer, TitledAction];

    /// The fewest letters that let a row lead by its title.
    private const int MinimumTitleLead = 3;

    #endregion

    #region Variables

    private readonly Func<PaletteContext, PaletteLeading, PaletteCandidate?> leads;

    #endregion

    #region Constructors

    private PaletteLeadRule(Func<PaletteContext, PaletteLeading, PaletteCandidate?> leads) => this.leads = leads;

    #endregion

    #region Actions - Leading

    /// The row this rule makes lead, or null when it names none.
    public PaletteCandidate? Leads(PaletteContext context, PaletteLeading leading) => leads(context, leading);

    /// The row the first rule that names one makes lead, or null when none does.
    public static PaletteCandidate? First(PaletteContext context, PaletteLeading leading) =>
        All.Select(rule => rule.Leads(context, leading)).FirstOrDefault(candidate => candidate is not null);

    /// Whether the text, three letters or more and not an address, spells
    /// enough of `entry`'s title from its start for its kind to lead by it.
    /// One ordinary word alone,
    /// as "archive", does not lead a command it only begins: Return would
    /// run the command on a word people search for.
    private static bool SpellsTitle(PaletteLeading leading, PaletteCandidate entry) {
        string text = leading.Query.Text;
        return text.Length >= MinimumTitleLead && !text.Contains('.', StringComparison.Ordinal)
            && !text.Contains('/', StringComparison.Ordinal) && entry.Row.Kind.TitleLeadShare is { } share
            && leading.Query.Prefixes(entry.Row.Title) && text.Length >= share * entry.Row.Title.Length
            && !OnlyBeginsACommand(entry.Row, AnswerText.Of(text)) && MayLead(entry.Row, leading);
    }

    /// Whether `row` may lead for the text: any row but a command that
    /// removes the person's tabs or data, which leads only when the text is
    /// one of its names whole.
    private static bool MayLead(PaletteRow row, PaletteLeading leading) =>
        row.Command is not { LeadsOnlyByName: true } command || NamesCommand(command, row.Title, leading.Query.Text);

    /// Whether a written answer may lead for the text: one whose "Do it"
    /// runs a command that removes the person's tabs or data, which Return
    /// on the answer runs, leads only when the text is one of the command's
    /// names whole.
    private static bool DoesNoHarm(AnswerCard card, PaletteLeading leading) =>
        card.Action?.Command is not { LeadsOnlyByName: true } command
        || NamesCommand(command, leading.Question.Commands.FirstOrDefault(offered => offered.Command == command)?.Title ?? command.Title,
            leading.Query.Text);

    /// Whether `title` holds every word of `text` but the small ones, as
    /// typed, unstemmed.
    private static bool HoldsAsTyped(string title, string text) {
        var words = AnswerText.Plain(title).Split(' ');
        return AnswerText.Plain(text).Split(' ').Where(word => !AnswerText.IsSmall(word)).All(words.Contains);
    }

    /// Whether `text` is, word for word, one of `command`'s names: its title
    /// as the platform shows it or as Ode spells it, its menu title, or a
    /// name an answer that runs it gives it. Words are compared unstemmed, so
    /// "archived tabs" does not name Archive Tab.
    private static bool NamesCommand(ShortcutCommand command, string shown, string text) {
        string typed = AnswerText.Plain(text);
        return AnswerText.Plain(shown) == typed || AnswerText.Plain(command.Title) == typed
            || command.MenuTitle is { } menu && AnswerText.Plain(menu) == typed
            || AnswerCatalog.Shipped.CommandNames.TryGetValue(command, out var names) && names.Any(name => AnswerText.Plain(name) == typed);
    }

    /// Whether `text` is, word for word (unstemmed), one of `row.Command`'s
    /// former names, and is either a multi-word imperative phrase or a browser
    /// word so ordinary single words ("boost", "zap") and plural web searches
    /// ("split windows") keep Return on the search.
    private static bool NamesFormerCommand(PaletteRow row, string text, AnswerText asked) {
        if (row.Command is not { FormerNames.Count: > 0 } command) return false;
        if (asked.Words.Count == 0) return false;
        if (asked.Words.Count == 1 && !AnswerCatalog.Shipped.BrowserWords.Contains(asked.Words[0])) return false;
        string typed = AnswerText.Plain(text);
        return command.FormerNames.Any(name => AnswerText.Plain(name) == typed);
    }

    /// Whether `asked` is one ordinary word that only begins `row`'s title,
    /// when the row is a command.
    private static bool OnlyBeginsACommand(PaletteRow row, AnswerText asked) =>
        row.Kind == PaletteRowKind.Command && asked.Words.Count == 1 && AnswerText.Of(row.Title).Words.Count > 1
        && !AnswerCatalog.Shipped.BrowserWords.Contains(asked.Words[0]);

    /// The command or settings page `card` runs, as a row, where the
    /// platform offers it.
    private static PaletteCandidate? ActionOf(AnswerCard card, PaletteSuggestions question, PalettePreferences preferences) {
        if (card.Action?.Command is { } command && preferences.Offers(PaletteSource.Actions)
            && question.Commands.FirstOrDefault(offered => offered.Command == command && command.OffersInPalette) is { } named)
            return new(CommandFinder.Row(named), PaletteSource.Actions, int.MaxValue, Place: null, MayLead: true);
        if (card.Action?.SettingsPage is { } name && preferences.Offers(PaletteSource.SettingsPages)
            && question.SettingsPages.FirstOrDefault(page => page.Name == name) is { } page)
            return new(SettingsPageFinder.Row(page), PaletteSource.SettingsPages, int.MaxValue, Place: null, MayLead: true);
        return null;
    }

    /// Whether the text spells the whole title of a ranked row whose kind
    /// leads only by its whole title, or of a settings page, which opening
    /// does what an answer about it could only explain.
    private static bool NamesWhole(PaletteLeading leading) =>
        leading.Ranked.Any(entry => entry.Row.Kind.TitleLeadShare is 0 or >= 1
            && leading.Query.Text.Length >= entry.Row.Title.Length && leading.Query.Prefixes(entry.Row.Title));

    /// The strongest tab on the host `completion` completes to, when it
    /// completes to the host alone; null otherwise or when none is on it.
    private static PaletteCandidate? OnHost(AddressMatch completion, PaletteLeading leading) {
        if (!Uri.TryCreate(completion.Opens, UriKind.Absolute, out var opens) || opens.AbsolutePath != "/" || opens.Query.Length > 0) return null;
        string host = PaletteMemory.WithoutWww(opens.Host.ToLowerInvariant());
        return leading.Ranked.Where(entry => entry.Row.TabId is not null && entry.Order?.Host == host).Order(PaletteOrder.Comparer)
            .FirstOrDefault();
    }

    #endregion
}
