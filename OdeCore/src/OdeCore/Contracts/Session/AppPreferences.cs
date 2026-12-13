using OdeCore.Domain;

namespace OdeCore.Contracts;

/// <summary>
/// The app-wide behavior preferences of one installation: what a window opens with,
/// page translation and its per-language rules, spelling, automatic Picture in
/// Picture, what closing a saved tab does, whether Split View focus follows the
/// pointer, whether local pages open with the developer toolbar, whether holding
/// a Most Recent Tab shortcut shows the recent tabs, how the command palette
/// ranks and arranges what it offers, which pinned and saved tabs show a
/// preview on hover, and whether a tab a page opens nests under the tab of that
/// page (<see cref="TabTree"/>), whether history remembers what pages played
/// so the Command Bar can go back to it, and whether copied or shared links
/// strip known tracking parameters. Translation rules are in
/// ordinal order of their source language. They stay on this device and never
/// become sync records.
/// </summary>
public sealed record AppPreferences(StartupBehavior Startup, bool OffersTranslation, bool AutomaticallyTranslates,
    IReadOnlyList<TranslationRule> TranslationRules, bool ChecksSpelling, bool AutomaticallyEntersPictureInPicture,
    SavedTabClosePolicy SavedTabClose, bool SavedTabFaviconReturnsToSavedUrl, bool SplitFocusFollowsMouse,
    bool AutomaticallyShowsDeveloperToolbar, bool ShowsRecentTabs, PalettePreferences Palette,
    TabPreviewPreferences TabPreviews, bool NestsTabsOpenedFromPages = false, FocusPreferences? Focus = null,
    bool RemembersMedia = AppPreferences.RemembersMediaByDefault,
    bool CleanCopiedLinks = AppPreferences.CleanCopiedLinksByDefault) {
    #region Static Variables

    /// Whether history remembers what pages played until the person turns it
    /// off: the owner's call, kept in this one place.
    public const bool RemembersMediaByDefault = true;

    /// Whether copying or sharing a link strips known tracking parameters by
    /// default until the person turns it off.
    public const bool CleanCopiedLinksByDefault = true;

    /// The documented defaults for a person who never chose, which a platform
    /// shows and applies until its session holds the record.
    public static AppPreferences Default { get; } = new(StartupBehavior.ShowStartPage, OffersTranslation: true,
        AutomaticallyTranslates: false, TranslationRules: [], ChecksSpelling: false, AutomaticallyEntersPictureInPicture: true,
        SavedTabClosePolicy.ResumeLastLocation, SavedTabFaviconReturnsToSavedUrl: false, SplitFocusFollowsMouse: false,
        AutomaticallyShowsDeveloperToolbar: true, ShowsRecentTabs: true, PalettePreferences.Default,
        TabPreviewPreferences.Default);

    #endregion

    #region Variables

    /// Collections are owned when constructed or replaced on a copy.
    public IReadOnlyList<TranslationRule> TranslationRules {
        get;
        init => field = [.. value];
    } = [.. TranslationRules];

    #endregion

    #region Actions - Translation

    /// Records a source language's translation choice through the rule set's
    /// alias rules.
    internal AppPreferences WithTranslationRule(string source, string target, bool isEnabled) =>
        this with { TranslationRules = AutomaticTranslationRules.Restore(TranslationRules).Set(source, target, isEnabled).Rules };

    #endregion

    #region Actions - Equality

    public bool Equals(AppPreferences? other) => other is not null
        && SameBehavior(other)
        && SamePresentation(other);

    private bool SameBehavior(AppPreferences other) =>
        Startup == other.Startup
        && OffersTranslation == other.OffersTranslation
        && AutomaticallyTranslates == other.AutomaticallyTranslates
        && TranslationRules.SequenceEqual(other.TranslationRules)
        && ChecksSpelling == other.ChecksSpelling
        && AutomaticallyEntersPictureInPicture == other.AutomaticallyEntersPictureInPicture
        && SavedTabClose == other.SavedTabClose
        && SavedTabFaviconReturnsToSavedUrl == other.SavedTabFaviconReturnsToSavedUrl;

    private bool SamePresentation(AppPreferences other) =>
        SplitFocusFollowsMouse == other.SplitFocusFollowsMouse
        && AutomaticallyShowsDeveloperToolbar == other.AutomaticallyShowsDeveloperToolbar
        && ShowsRecentTabs == other.ShowsRecentTabs
        && Palette.Equals(other.Palette)
        && TabPreviews.Equals(other.TabPreviews)
        && NestsTabsOpenedFromPages == other.NestsTabsOpenedFromPages
        && RemembersMedia == other.RemembersMedia
        && CleanCopiedLinks == other.CleanCopiedLinks
        && (Focus ?? FocusPreferences.Default).Equals(other.Focus ?? FocusPreferences.Default);

    public override int GetHashCode() => HashCode.Combine(Startup, OffersTranslation, AutomaticallyTranslates,
        TranslationRules.Count, ChecksSpelling, AutomaticallyEntersPictureInPicture, SavedTabClose,
        HashCode.Combine(SavedTabFaviconReturnsToSavedUrl, SplitFocusFollowsMouse, AutomaticallyShowsDeveloperToolbar, ShowsRecentTabs,
            Palette, TabPreviews, NestsTabsOpenedFromPages, HashCode.Combine(RemembersMedia, CleanCopiedLinks)));

    #endregion
}
