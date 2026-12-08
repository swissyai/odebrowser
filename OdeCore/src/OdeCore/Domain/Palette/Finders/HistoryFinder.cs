using OdeCore.Contracts;

namespace OdeCore.Domain;

/// The Space's newest history entries that match, ranked by how well they
/// match and how often and recently their page was visited. One that starts
/// with the text and was used enough may lead.
internal sealed class HistoryFinder : PaletteFinder {
    #region Static Variables

    /// The newest history entries a query ranks.
    public const int Scan = 1_500;

    private static readonly PaletteSignal[] signals = [PaletteSignal.Learned, PaletteSignal.Usage, PaletteSignal.Match];

    #endregion

    #region Variables

    protected override IReadOnlyList<PaletteSignal> Signals => signals;

    protected override bool MayLead => true;

    #endregion

    #region Actions - Finding

    internal override IEnumerable<PaletteCandidate> Find(PaletteContext context, PaletteSource source, PaletteQuery query,
        PaletteSuggestions question, bool narrowed) {
        if (context.Space is not { } space) yield break;
        var filter = HistoryTimeFilter.Of(query.Text, context.Now, context.Zone);
        HashSet<Guid>? yielded = filter is null ? null : [];
        int scan = Math.Min(Scan, space.History.Count);
        for (int index = 0; index < scan; index++) {
            var entry = space.History[index];
            var text = PlaceText.Of(entry);
            if (context.Evidence(query, text, entry: entry) is not { } evidence) continue;
            yielded?.Add(entry.Id);
            yield return Candidate(context, source, entry, text, evidence);
        }
        if (filter is null) yield break;
        for (int index = 0; index < scan; index++) {
            var entry = space.History[index];
            if (yielded!.Contains(entry.Id) || !filter.Contains(entry.LastVisitedAt)) continue;
            var text = PlaceText.Of(entry);
            if (context.Evidence(filter.Subject, text, entry: entry) is not { } evidence) continue;
            yield return Candidate(context, source, entry, text, evidence);
        }
    }

    private PaletteCandidate Candidate(PaletteContext context, PaletteSource source, HistoryEntryState entry, PlaceText text,
        PaletteEvidence evidence) {
        string title = entry.Title.Length > 0 ? entry.Title : text.SpelledHost ?? entry.Url;
        var row = PaletteRow.Of(PaletteRowKind.History, title, entry.Url, subject: entry.Id, address: entry.Url);
        return Scored(context, source, row, evidence, text.Place, Matching(evidence));
    }

    #endregion
}
