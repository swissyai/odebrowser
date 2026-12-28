namespace OdeCore.Contracts;

/// The palette's rows, in the groups it shows them, first to last. The first
/// row is what Return activates: the best match when one clearly leads, else
/// the address or search for the text. `Completion` completes the text as an
/// address the Space already knows, or is null. `SuggestionAddress` is where
/// the platform may fetch search suggestions for the text, or null when the
/// window is private, the Space does not offer them, the person narrowed the
/// palette, or the provider has none. `OfferedSearch` is the search provider
/// Tab would enter for the text, and `OfferedScope` the scope; each is null
/// when Tab offers none. `MatchingProviders` are every provider the text
/// names or starts to name while it is one word, closest first, which the
/// palette offers as chips. `Entry` is the provider or scope the text names
/// in the palette's notation, which the platform enters at once, or null.
/// `DefinitionTerm` is the word the platform may look up in the device's
/// dictionary for a definition card, or null when the palette wants none.
/// `WebLookup` is where the platform may look the text up for an
/// encyclopedia card, after the same pause as suggestions and only when no
/// definition answers it first, or null when the palette asks for none.
/// `TranslationLookup` is a phrase and named language for an optional,
/// on-device answer. It never changes the first/Return search action.
/// `GenerativeLookup` authorizes a private, typed-text-only native preview.
/// `KeepsQueryPrivate` forbids background network lookups and choice learning
/// even when the private request is incomplete or ineligible for generation.
/// An explicitly selected Search still runs the person's search.
public sealed record PaletteAnswer(IReadOnlyList<PaletteGroup> Groups, AddressCompletion? Completion, string? SuggestionAddress,
    SearchOffer? OfferedSearch, PaletteScope? OfferedScope, IReadOnlyList<SearchProvider> MatchingProviders, PaletteEntry? Entry,
    string? DefinitionTerm = null, PaletteWebLookup? WebLookup = null, PaletteTranslationLookup? TranslationLookup = null,
    PaletteGenerativeLookup? GenerativeLookup = null, bool KeepsQueryPrivate = false) {
    #region Variables

    /// Collections are owned when constructed or replaced on a copy.
    public IReadOnlyList<SearchProvider> MatchingProviders {
        get;
        init => field = [.. value];
    } = [.. MatchingProviders];

    #endregion
}

/// What a person typed in the palette's notation: `$` and a search
/// provider's shortcut or name, or a scope's `@` keyword, then a space. The
/// platform enters `Provider` or `Scope`, whichever is set, without waiting
/// for Tab, and keeps `Text`, what followed the space, as what is typed.
public sealed record PaletteEntry(SearchProvider? Provider, PaletteScope? Scope, string Text);

/// The search provider Tab enters for what a person typed: the closest that
/// the text names or starts to name. Tab takes the offer over accepting a
/// completion when the text is exactly one of the provider's shortcuts,
/// `BeatsCompletion`; any other waits until no completion shows.
public sealed record SearchOffer(SearchProvider Provider, bool BeatsCompletion);

/// Completes what a person typed, `Typed`, as an address the Space already
/// knows: `Suffix` follows the text as typed, and accepting the completion
/// leaves `Accepted`, the address it opens, which may name a scheme or a
/// `www.` the person did not type.
public sealed record AddressCompletion(string Typed, string Suffix, string Accepted);

/// Rows of one section of the palette, in the order it ranked them.
public sealed record PaletteGroup(PaletteSection Section, IReadOnlyList<PaletteRow> Rows);

/// One thing the palette offers. Activating it shows `TabId`, opens `Address`,
/// performs `Command`, enters the search provider `Provider`, opens the settings page
/// `SettingsPage`, narrows to `Scope` or runs the written answer `Answer`, whichever it names. `SubjectId` is
/// what the row stands for when that is not its target: the folder a folder
/// row opens the first tab of, a history entry, a Space to switch to or an
/// archived tab to reopen. A search row names the provider it searches with
/// in `Provider`. `Symbol` is the SF Symbol the row wears when no tab icon or
/// provider icon stands for it. `Reason` says why the row ranked where it did.
/// `TopResult`, on a row that searches with an engine, is the address Shift-
/// Return opens instead of the results: the search's first result, which
/// the engine redirects the tab to, or null where the search has none.
/// `Card` is the short answer a card row shows. `Emphasis` is what of the
/// title the platform sets in bold for what was typed, or null for a title
/// that keeps one weight. `ContinuesMedia` marks a row that goes back to what
/// a page played; its `Subtitle`, the site and how far in it stands or when
/// it last played, follows its title in place of the page's domain.
/// `SearchesDefault` marks the search with the person's default engine, the
/// one plain typing searches with, which the platform shows as what was typed
/// alone, `Subtitle`, while VoiceOver still names the engine, `Title`.
/// `HttpFallback` is the http address that loads instead when `Address`, the
/// https address Ode chose for a site typed without a scheme, can't be
/// reached; a row that opens an address the Space holds has none.
/// `BatchAction` holds the exact tab IDs and addresses an explicit reversible
/// restore or archive row acts on, or null for single-target rows.
/// `KeepsDetail` preserves `Subtitle` verbatim as the row's visible detail
/// (for domain, local time, profile identity, or preview evidence) rather than
/// collapsing an address row's detail to its bare host.
public sealed record PaletteRow(PaletteRowKind Kind, string Title, string Subtitle, string Symbol, Guid? SubjectId, Guid? TabId,
    string? Address, ShortcutCommand? Command, SearchProvider? Provider, string? SettingsPage, PaletteScope? Scope, PaletteReason? Reason,
    AnswerCard? Answer = null, string? TopResult = null, PaletteCard? Card = null, PaletteEmphasis? Emphasis = null,
    bool ContinuesMedia = false, bool SearchesDefault = false, string? HttpFallback = null, PaletteBatchAction? BatchAction = null,
    bool KeepsDetail = false, PaletteExtractFormat? ExtractFormat = null) {
    #region Variables

    /// Whether the row opens Settings itself, on its first page, rather than
    /// one of its pages. The core alone reads it; it is not part of the
    /// contract.
    internal bool OpensSettings { get; init; }

    #endregion

    #region Constructors

    /// A row of `kind` with only what it names, wearing its kind's symbol
    /// unless it names its own.
    internal static PaletteRow Of(PaletteRowKind kind, string title, string subtitle, string? symbol = null, Guid? subject = null,
        Guid? tab = null, string? address = null, ShortcutCommand? command = null, SearchProvider? provider = null, string? page = null,
        PaletteScope? scope = null, PaletteReason? reason = null, AnswerCard? answer = null, string? topResult = null,
        PaletteCard? card = null, string? httpFallback = null, PaletteBatchAction? batchAction = null, bool keepsDetail = false,
        PaletteExtractFormat? extractFormat = null) =>
        new(kind, title, subtitle, symbol ?? kind.Symbol, subject, tab, address, command, provider, page, scope, reason, answer, topResult,
            card, HttpFallback: httpFallback, BatchAction: batchAction, KeepsDetail: keepsDetail, ExtractFormat: extractFormat);

    #endregion
}

/// The exact tab IDs and addresses an explicit palette batch row acts on when
/// activated: archived tab IDs and history URLs to restore for a `RestoreSet`
/// row, or open tab IDs to archive for an `ArchiveSet` row.
public sealed record PaletteBatchAction(string Label, IReadOnlyList<Guid> TabIds, IReadOnlyList<string> Addresses,
    int AlreadyOpenCount = 0, int KeptCount = 0) {
    #region Variables

    /// Collections are owned when constructed or replaced on a copy.
    public IReadOnlyList<Guid> TabIds {
        get;
        init => field = [.. value];
    } = [.. TabIds];

    public IReadOnlyList<string> Addresses {
        get;
        init => field = [.. value];
    } = [.. Addresses];

    #endregion

    #region Actions - Equality

    public bool Equals(PaletteBatchAction? other) => ReferenceEquals(this, other) || other is not null
        && Label == other.Label
        && AlreadyOpenCount == other.AlreadyOpenCount
        && KeptCount == other.KeptCount
        && TabIds.SequenceEqual(other.TabIds)
        && Addresses.SequenceEqual(other.Addresses);

    public override int GetHashCode() => HashCode.Combine(Label, TabIds.Count, Addresses.Count, AlreadyOpenCount, KeptCount);

    #endregion
}

/// A command the palette may offer, with the title and section title the
/// platform shows for it, which ranking matches what a person types against.
public sealed record PaletteCommand(ShortcutCommand Command, string Title, string SectionTitle);

/// A settings page the palette may open, named as the platform's settings name
/// it, with its title and the words a person might type to find it.
public sealed record PaletteSettingsPage(string Name, string Title, string Terms);

/// A locally computed semantic similarity score (0..1) for one candidate record
/// in the current unlocked Space, supplied transiently by the platform for
/// private `@local` recall. Never persisted, learned, or synchronized.
public sealed record PaletteSemanticMatch(Guid? RecordId, string? Place, double Score);
