using OdeCore.Contracts;

namespace OdeCore.Domain;

internal static partial class LocalIntent {
    #region Static Variables

    private const double MinimumSemanticScore = 0.25;
    private const int SemanticBoostScale = 260;
    private const int SemanticMatchScale = 480;

    #endregion

    #region Actions - Hybrid Semantic Recall

    /// Fuses optional locally computed semantic similarity scores into `@local`
    /// candidates while keeping `OdeCore` the single authoritative ranker and
    /// respecting enabled `PalettePreferences` sources and Space lock state.
    public static List<PaletteCandidate> MergeSemanticMatches(PaletteContext context, List<PaletteCandidate> lexical,
        IReadOnlyList<PaletteSemanticMatch>? semanticMatches) {
        if (semanticMatches is null || semanticMatches.Count == 0 || context.Space is null) return lexical;
        var (byId, byPlace) = IndexSemanticMatches(semanticMatches);
        if (byId.Count == 0 && byPlace.Count == 0) return lexical;

        var seenIds = new HashSet<Guid>();
        var seenPlaces = new HashSet<string>(StringComparer.Ordinal);
        List<PaletteCandidate> merged = new(lexical.Count + semanticMatches.Count);
        foreach (var candidate in lexical) {
            RecordSeen(candidate, seenIds, seenPlaces);
            double score = BestSemanticScore(candidate, byId, byPlace);
            merged.Add(score >= MinimumSemanticScore
                ? candidate with { Score = candidate.Score + (int)Math.Round(score * SemanticBoostScale) }
                : candidate);
        }
        foreach (var record in CollectRecords(context, includeArchived: true, includeShownTab: false)) {
            if (IsAlreadyIncluded(record, seenIds, seenPlaces)) continue;
            double score = BestSemanticScore(record, byId, byPlace);
            if (score < MinimumSemanticScore) continue;
            merged.Add(SemanticCandidate(record, context, score));
        }
        return merged;
    }

    private static (Dictionary<Guid, double> ById, Dictionary<string, double> ByPlace) IndexSemanticMatches(
        IReadOnlyList<PaletteSemanticMatch> semanticMatches) {
        Dictionary<Guid, double> byId = [];
        Dictionary<string, double> byPlace = new(StringComparer.Ordinal);
        foreach (var match in semanticMatches) {
            if (!double.IsFinite(match.Score) || match.Score < MinimumSemanticScore) continue;
            double clamped = Math.Clamp(match.Score, 0, 1);
            if (match.RecordId is { } id)
                byId[id] = byId.TryGetValue(id, out double prev) ? Math.Max(prev, clamped) : clamped;
            if (!string.IsNullOrWhiteSpace(match.Place)) {
                string key = PaletteMemory.Place(match.Place) ?? match.Place.Trim().ToLowerInvariant();
                byPlace[key] = byPlace.TryGetValue(key, out double prev) ? Math.Max(prev, clamped) : clamped;
            }
        }
        return (byId, byPlace);
    }

    private static void RecordSeen(PaletteCandidate candidate, HashSet<Guid> seenIds, HashSet<string> seenPlaces) {
        if (candidate.Row.TabId is { } tabId) seenIds.Add(tabId);
        if (candidate.Row.SubjectId is { } subjectId) seenIds.Add(subjectId);
        if (candidate.Place is { } place) seenPlaces.Add(place);
    }

    private static bool IsAlreadyIncluded(LocalRecord record, HashSet<Guid> seenIds, HashSet<string> seenPlaces) {
        if (record.TabId is { } tabId && seenIds.Contains(tabId)) return true;
        if (record.SubjectId is { } subjectId && seenIds.Contains(subjectId)) return true;
        return record.Text.Place is { } place && seenPlaces.Contains(place);
    }

    private static double BestSemanticScore(PaletteCandidate candidate, Dictionary<Guid, double> byId, Dictionary<string, double> byPlace) {
        double best = 0;
        if (candidate.Row.TabId is { } tabId && byId.TryGetValue(tabId, out double tabScore)) best = Math.Max(best, tabScore);
        if (candidate.Row.SubjectId is { } subjectId && byId.TryGetValue(subjectId, out double subjectScore))
            best = Math.Max(best, subjectScore);
        if (candidate.Place is { } place && byPlace.TryGetValue(place, out double placeScore)) best = Math.Max(best, placeScore);
        return best;
    }

    private static double BestSemanticScore(LocalRecord record, Dictionary<Guid, double> byId, Dictionary<string, double> byPlace) {
        double best = 0;
        if (record.TabId is { } tabId && byId.TryGetValue(tabId, out double tabScore)) best = Math.Max(best, tabScore);
        if (record.SubjectId is { } subjectId && byId.TryGetValue(subjectId, out double subjectScore))
            best = Math.Max(best, subjectScore);
        if (record.Text.Place is { } place && byPlace.TryGetValue(place, out double placeScore)) best = Math.Max(best, placeScore);
        return best;
    }

    private static PaletteCandidate SemanticCandidate(LocalRecord record, PaletteContext context, double similarity) {
        var row = EvidenceRow(record, context, showTime: true, notePrefix: "Semantic match");
        var source = record.Kind switch {
            LocalRecordKind.OpenTab => PaletteSource.OpenTabs,
            LocalRecordKind.PinnedTab or LocalRecordKind.SavedTab => PaletteSource.Saved,
            LocalRecordKind.ArchivedTab => PaletteSource.ArchivedTabs,
            _ => PaletteSource.History,
        };
        int score = (int)Math.Round(similarity * SemanticMatchScale) + SourceBonus(record.Kind);
        var order = new PaletteOrder(Typed: false, Offset: int.MaxValue, TypedUses: 0, IsHostOnly: record.Text.IsHostOnly,
            Visits: 0, LastUsed: record.Timestamp, Title: record.DisplayTitle, Host: record.Text.Host, Core: record.Text.Core);
        return new(row, source, score, record.Text.Place, MayLead: false, order);
    }

    #endregion

    #region Actions - Private Page Extraction (@extract)

    /// Answers inside the `@extract` private scope: offers one-keystroke
    /// structured extraction formats for the active webpage and, when Split
    /// View is active, multi-pane comparison synthesis. Always marks
    /// `KeepsQueryPrivate = true` with zero remote lookups or habit learning.
    public static PaletteAnswer ExtractScopeAnswer(PaletteContext context, PaletteQuery query) {
        if (context.Space is null) {
            return PrivateAnswer([new(PaletteSection.Card, [NoteRow("Current Space is locked",
                "Unlock this Space to extract structured data from its active page.")])]);
        }
        var shownTab = context.ShownTabId is { } shownId
            ? context.Space.Tabs.FirstOrDefault(tab => tab.Id == shownId) : null;
        if (shownTab is null || !IsExtractableWebPage(shownTab)) {
            return PrivateAnswer([new(PaletteSection.Card, [NoteRow("Open a webpage to extract",
                "Select a tab showing a webpage, then type @extract.")])]);
        }
        int splitPaneCount = shownTab.SplitGroupId is { } groupId
            ? context.Space.Tabs.Count(tab => tab.SplitGroupId == groupId) : 0;
        bool hasSplitView = splitPaneCount >= 2;
        var available = PaletteExtractFormat.All.Where(format => !format.RequiresSplitView || hasSplitView).ToList();
        var filtered = query.IsEmpty ? available : available.Where(format => format.Matches(query.Text)).ToList();
        var offered = filtered.Count > 0 ? filtered : available;
        if (hasSplitView && query.IsEmpty)
            offered = [.. offered.OrderByDescending(format => format.RequiresSplitView)];

        string focus = query.IsEmpty ? "" : query.Text.Trim();
        List<PaletteRow> rows = [.. offered.Select(format => ExtractRow(format, shownTab, splitPaneCount, focus))];
        return PrivateAnswer([new(PaletteSection.Actions, rows)]);
    }

    private static bool IsExtractableWebPage(TabState tab) {
        if (tab.IsStartPage || string.IsNullOrWhiteSpace(tab.Url)) return false;
        return Uri.TryCreate(tab.Url, UriKind.Absolute, out var uri)
            && (uri.Scheme.Equals("http", StringComparison.OrdinalIgnoreCase)
                || uri.Scheme.Equals("https", StringComparison.OrdinalIgnoreCase));
    }

    private static PaletteRow ExtractRow(PaletteExtractFormat format, TabState shownTab, int splitPaneCount, string focus) {
        string target = format.RequiresSplitView
            ? $"{splitPaneCount} Split View panes"
            : (string.IsNullOrWhiteSpace(shownTab.DisplayTitle) ? "Active page" : shownTab.DisplayTitle);
        string subtitle = focus.Length > 0
            ? $"{format.Subtitle} · {target} · Focus: “{focus}”"
            : $"{format.Subtitle} · {target}";
        return PaletteRow.Of(PaletteRowKind.ExtractPage, format.Title, subtitle, symbol: format.Symbol, tab: shownTab.Id,
            keepsDetail: true, extractFormat: format);
    }

    #endregion
}
