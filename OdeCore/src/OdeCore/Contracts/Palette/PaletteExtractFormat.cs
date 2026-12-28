namespace OdeCore.Contracts;

/// A structured output format offered inside the private `@extract` Command Bar
/// scope: single-page Markdown Table, JSON, CSV, Brief, or multi-pane Split View
/// comparison. A format travels as its index in `All`, so `All` is append-only.
public sealed class PaletteExtractFormat {
    #region Static Variables

    public static readonly PaletteExtractFormat MarkdownTable = new(name: "markdownTable", title: "Extract as Markdown Table",
        subtitle: "Copy structured table from this page", symbol: "tablecells", keywords: ["table", "markdown", "md"]);
    public static readonly PaletteExtractFormat Json = new(name: "json", title: "Extract as JSON",
        subtitle: "Copy structured JSON from this page", symbol: "curlybraces", keywords: ["json", "data", "object"]);
    public static readonly PaletteExtractFormat Csv = new(name: "csv", title: "Extract as CSV",
        subtitle: "Copy comma-separated rows from this page", symbol: "tablecells.badge.ellipsis", keywords: ["csv", "spreadsheet"]);
    public static readonly PaletteExtractFormat Brief = new(name: "brief", title: "Extract as Brief",
        subtitle: "Copy structured summary from this page", symbol: "doc.plaintext", keywords: ["brief", "summary", "outline"]);
    public static readonly PaletteExtractFormat CompareSplitPanes = new(name: "compareSplitPanes", title: "Compare Split View panes",
        subtitle: "Synthesize visible split panes into a comparison table", symbol: "rectangle.split.2x1",
        keywords: ["compare", "split", "diff", "panes"], requiresSplitView: true);

    public static IReadOnlyList<PaletteExtractFormat> All { get; } = [MarkdownTable, Json, Csv, Brief, CompareSplitPanes];

    #endregion

    #region Variables

    public string Name { get; }

    [Localized]
    public string Title { get; }

    [Localized]
    public string Subtitle { get; }

    public string Symbol { get; }

    public IReadOnlyList<string> Keywords { get; }

    public bool RequiresSplitView { get; }

    #endregion

    #region Constructors

    private PaletteExtractFormat(string name, string title, string subtitle, string symbol, IReadOnlyList<string> keywords,
        bool requiresSplitView = false) {
        Name = name;
        Title = title;
        Subtitle = subtitle;
        Symbol = symbol;
        Keywords = keywords;
        RequiresSplitView = requiresSplitView;
    }

    #endregion

    #region Actions - Lookup

    public static PaletteExtractFormat? Named(string? name) => All.FirstOrDefault(format => format.Name == name);

    /// Whether `text` starts or contains one of this format's keywords or title words.
    internal bool Matches(string text) {
        if (string.IsNullOrWhiteSpace(text)) return true;
        string trimmed = text.Trim();
        return Title.Contains(trimmed, StringComparison.OrdinalIgnoreCase)
            || Keywords.Any(keyword => keyword.StartsWith(trimmed, StringComparison.OrdinalIgnoreCase)
                || trimmed.Contains(keyword, StringComparison.OrdinalIgnoreCase));
    }

    #endregion
}
