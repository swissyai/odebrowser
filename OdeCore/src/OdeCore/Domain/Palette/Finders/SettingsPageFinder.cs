using OdeCore.Contracts;

namespace OdeCore.Domain;

/// The settings pages the platform offers whose title, terms or initials
/// match, once two letters are typed, and Settings itself, which opens on the
/// first page, for text that starts its name or names it as Preferences, the
/// name macOS gave it before.
internal sealed class SettingsPageFinder : PaletteFinder {
    #region Static Variables

    /// Settings itself, as its row is titled.
    private const string SettingsTitle = "Settings";

    /// What Settings was called before macOS 13, which people still type.
    private const string FormerName = "Preferences";

    /// The menu Settings lives in, which its row names as a command row names
    /// its menu.
    private const string MenuTitle = "Ode";

    #endregion

    #region Actions - Finding

    internal override IEnumerable<PaletteCandidate> Find(PaletteContext context, PaletteSource source, PaletteQuery query,
        PaletteSuggestions question, bool narrowed) {
        if (query.Text.Length < 2) yield break;
        if (question.SettingsPages.Count > 0 && query.Score(SettingsTitle, FormerName) is { } named) {
            var settings = PaletteRow.Of(PaletteRowKind.SettingsPage, SettingsTitle, MenuTitle,
                page: question.SettingsPages[0].Name) with { OpensSettings = true };
            yield return Scored(context, source, settings, context.Matched(query, settings, named), place: null, fallback: null);
        }
        foreach (var page in question.SettingsPages) {
            if ((query.Score(page.Title, page.Terms) ?? query.Initials(page.Title)) is not { } score) continue;
            var row = Row(page);
            yield return Scored(context, source, row, context.Matched(query, row, score), place: null, fallback: null);
        }
    }

    /// The row that opens `page`.
    internal static PaletteRow Row(PaletteSettingsPage page) =>
        PaletteRow.Of(PaletteRowKind.SettingsPage, page.Title, "Settings", page: page.Name);

    /// Whether `row` is Settings itself, rather than one of its pages.
    internal static bool IsSettings(PaletteRow row) => row.OpensSettings;

    /// Whether `text` names Settings whole by its former name.
    internal static bool IsFormerName(string text) => string.Equals(text.Trim(), FormerName, StringComparison.OrdinalIgnoreCase);

    #endregion
}
