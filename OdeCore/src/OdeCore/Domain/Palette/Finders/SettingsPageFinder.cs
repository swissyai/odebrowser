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

    #endregion

    #region Actions - Finding

    internal override IEnumerable<PaletteCandidate> Find(PaletteContext context, PaletteSource source, PaletteQuery query,
        PaletteSuggestions question, bool narrowed) {
        if (query.Text.Length < 2) yield break;
        if (question.SettingsPages.Count > 0 && query.Score(SettingsTitle, FormerName) is { } named) {
            var settings = PaletteRow.Of(PaletteRowKind.SettingsPage, SettingsTitle, question.SettingsPages[0].Title,
                page: question.SettingsPages[0].Name);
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
    internal static bool IsSettings(PaletteRow row) =>
        row.Kind == PaletteRowKind.SettingsPage && row.Title == SettingsTitle && row.Subtitle != "Settings";

    /// Whether `text` names Settings whole by its former name.
    internal static bool IsFormerName(string text) => string.Equals(text.Trim(), FormerName, StringComparison.OrdinalIgnoreCase);

    #endregion
}
