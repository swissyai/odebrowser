using System.Text.RegularExpressions;

using OdeCore.Contracts;

namespace OdeCore.Domain;

internal static partial class LocalIntent {
    #region Types

    private sealed record RefindRequest(LocalArtifactKind? Artifact, IReadOnlyList<string> ContentTerms, LocalTimeWindow? Window,
        string DisplaySubject, bool AsksDiscussion);

    #endregion

    #region Static Variables

    [GeneratedRegex(
        @"^(?:(?:find|show(?:\s+me)?|open|pull\s+up|where(?:'s|\s+is)|what(?:'s|\s+was))\s+)?(?:that|the|my)\s+",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex RecallOpener();

    [GeneratedRegex(
        @"\b(?:i\s+was|i\s+had|i\s+read|i\s+saw|i\s+checked|i\s+visited|i\s+opened|i\s+found|i\s+compared|i\s+evaluated|we\s+were|that\s+i)\b",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex PersonalRecallClause();

    [GeneratedRegex(
        @"^(?:paper|article|doc|docs|documentation|guide|blog\s+post|post|video|pdf|repo|repository|study|reference)\s+(?:about|on|for|regarding|from)\s+",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex ArtifactTopicOpener();

    #endregion

    #region Actions - Refind Parsing

    private static RefindRequest? TryParseRefind(string text, DateTimeOffset now, TimeZoneInfo zone) {
        var window = LocalTimeWindow.Extract(text, now, zone);
        bool hasRecallOpener = RecallOpener().IsMatch(text);
        bool hasPersonalClause = PersonalRecallClause().IsMatch(text);
        bool hasArtifactTopic = ArtifactTopicOpener().IsMatch(text);
        bool hasPartOfDay = window is { IsPartOfDay: true };
        if (!hasRecallOpener && !hasPersonalClause && !hasArtifactTopic && !hasPartOfDay) return null;

        string subject = window?.Remainder ?? text;
        var words = Tokenize(subject);
        if (words.Count == 0) return null;
        var artifact = LocalArtifactKind.FindIn(words);
        bool asksDiscussion = LocalArtifactKind.QueryAsksDiscussion(words);
        List<string> contentTerms = [];
        foreach (var word in words) {
            if (StopWords.Contains(word)) continue;
            if (artifact is { } found && found.Kind.MatchesQueryTerm(word)) continue;
            if (contentTerms.Contains(word, StringComparer.OrdinalIgnoreCase)) continue;
            contentTerms.Add(word);
        }
        // Require either a recognizable artifact + time/recall cue or >= 1 content term.
        if (artifact is null && contentTerms.Count == 0) return null;
        // An ordinary article or determiner (e.g. “the 2 times table”) is not a recall request.
        if (artifact is null && !hasPersonalClause && window is null) return null;
        if (artifact?.Kind == LocalArtifactKind.Video && words.Any(word => word is "watched" or "played"))
            return null;
        string display = artifact?.Kind.DisplayName ?? string.Join(' ', contentTerms);
        return new(artifact?.Kind, contentTerms, window, display, asksDiscussion);
    }

    #endregion

    #region Actions - Refind Resolution

    private static PaletteAnswer ResolveRefind(PaletteContext context, RefindRequest request) {
        if (context.Space is null) {
            return PrivateAnswer([new(PaletteSection.Card, [NoteRow("Current Space is locked",
                "Unlock this Space to search its tabs and history.")])]);
        }
        if (!HasAnySearchableSource(context)) {
            return PrivateAnswer([new(PaletteSection.Card, [NoteRow("Local sources are turned off",
                "Turn on Open Tabs, Saved, or History in Settings → Command Bar to re-find pages locally.")])]);
        }
        var filter = RefindHistoryFilter(request);
        var records = CollectRecords(context, includeArchived: true, request.Window, includeShownTab: false,
            historyFilter: filter);
        var scored = ScoreRefindCandidates(records, request);
        if (scored.Count == 0) return RefindEmptyAnswer(context, request);

        List<PaletteGroup> groups = [];
        var top = scored[0];
        groups.Add(new(PaletteSection.TopHit, [RefindRow(top.Record, request, context)]));

        if (request.Window is { } window) {
            string range = window.FormatRange(context.Now, context.Zone);
            groups.Add(new(PaletteSection.Card, [NoteRow($"Filtered to {window.Label}",
                $"{range} · Matches in {SpaceLabel(context)}")]));
        }

        var rest = scored.Skip(1).Take(6).Select(item => RefindRow(item.Record, request, context)).ToList();
        if (rest.Count > 0) groups.Add(new(PaletteSection.Results, rest));
        return PrivateAnswer(groups);
    }

    private static PaletteRow RefindRow(LocalRecord record, RefindRequest request, PaletteContext context) {
        string? note = request.Artifact is not null && !request.AsksDiscussion
            && LocalArtifactKind.IsSecondaryDiscussion(record.Text) ? "Discussion" : null;
        return EvidenceRow(record, context, showTime: true, notePrefix: note);
    }

    /// Zero-allocation history pre-filter so all eligible history beyond 2,500
    /// entries is scanned without allocating `PlaceText` for non-matching rows.
    private static Func<HistoryEntryState, bool>? RefindHistoryFilter(RefindRequest request) {
        if (request.ContentTerms.Count > 0) {
            int required = RequiredTermCount(request.ContentTerms.Count, request.Artifact is not null);
            bool requireAll = required >= request.ContentTerms.Count;
            var terms = request.ContentTerms;
            return entry => {
                if (requireAll) {
                    for (int index = 0; index < terms.Count; index++)
                        if (!RawContainsTerm(entry, terms[index])) return false;
                    return true;
                }
                int hits = 0;
                for (int index = 0; index < terms.Count; index++)
                    if (RawContainsTerm(entry, terms[index])) hits++;
                return hits >= required;
            };
        }
        return request.Artifact is { } artifact ? entry => artifact.FastMatches(entry.Title, entry.Url) : null;
    }

    private static List<(LocalRecord Record, int Score)> ScoreRefindCandidates(List<LocalRecord> records, RefindRequest request) {
        List<(LocalRecord Record, int Score)> matches = [];
        int requiredTerms = RequiredTermCount(request.ContentTerms.Count, request.Artifact is not null);
        foreach (var record in records) {
            if (ScoreRefindRecord(record, request, requiredTerms) is { } score)
                matches.Add((record, score));
        }
        return [.. matches.OrderByDescending(item => item.Score)
            .ThenBy(item => item.Record.Priority)
            .ThenByDescending(item => item.Record.Timestamp)];
    }

    private static int? ScoreRefindRecord(LocalRecord record, RefindRequest request, int requiredTerms) {
        int artifactScore = request.Artifact?.Score(record.Text) ?? 0;
        int primaryDelta = PrimaryVsDiscussionAdjustment(record, request);
        if (request.ContentTerms.Count == 0) {
            if (request.Artifact is not null && artifactScore == 0) return null;
            return artifactScore + primaryDelta + SourceBonus(record.Kind);
        }
        int matchedCount = 0;
        int termPoints = 0;
        foreach (var term in request.ContentTerms) {
            int hit = MatchTerm(term, record);
            if (hit > 0) {
                matchedCount++;
                termPoints += hit;
            }
        }
        if (matchedCount < requiredTerms) return null;
        if (matchedCount < request.ContentTerms.Count && artifactScore == 0) return null;
        int coverageBonus = matchedCount == request.ContentTerms.Count ? 400 : 0;
        return termPoints + artifactScore + primaryDelta + coverageBonus + SourceBonus(record.Kind);
    }

    /// Ranks a primary research study / documentation page above a secondary
    /// discussion or commentary page when supported by local evidence, unless
    /// the query explicitly asked for a discussion.
    private static int PrimaryVsDiscussionAdjustment(LocalRecord record, RefindRequest request) {
        if (request.Artifact is not { } artifact || request.AsksDiscussion) return 0;
        if (LocalArtifactKind.IsSecondaryDiscussion(record.Text)) return -220;
        return artifact.IsPrimary(record.Text) ? 180 : 0;
    }

    private static int RequiredTermCount(int totalTerms, bool hasArtifact) => totalTerms switch {
        <= 0 => 0,
        1 => 1,
        2 => 2,
        _ => hasArtifact ? Math.Max(2, (int)Math.Ceiling(totalTerms * 0.67)) : totalTerms,
    };

    private static int SourceBonus(LocalRecordKind kind) => kind switch {
        LocalRecordKind.OpenTab => 320,
        LocalRecordKind.PinnedTab => 220,
        LocalRecordKind.SavedTab => 200,
        LocalRecordKind.History => 60,
        LocalRecordKind.ArchivedTab => 40,
        _ => 0,
    };

    private static PaletteAnswer RefindEmptyAnswer(PaletteContext context, RefindRequest request) {
        string what = request.Artifact is { } kind
            ? (request.ContentTerms.Count > 0 ? $"{kind.DisplayName} about “{string.Join(' ', request.ContentTerms)}”" : kind.DisplayName)
            : $"“{string.Join(' ', request.ContentTerms)}”";
        string when = request.Window is { } window ? $" {window.Label}" : "";
        string rangeNote = request.Window is { } explicitWindow ? $"{explicitWindow.FormatRange(context.Now, context.Zone)} · " : "";
        string title = $"No matching {what} found{when}";
        string subtitle = $"{rangeNote}Checked enabled local sources in {SpaceLabel(context)}";
        string body = "Nothing in this Space matched that request. Try fewer words or a different time.";
        return PrivateAnswer([new(PaletteSection.Card, [NoteRow(title, subtitle, body)])]);
    }

    #endregion
}
