using System.Text.RegularExpressions;

using OdeCore.Contracts;

namespace OdeCore.Domain;

internal static partial class LocalIntent {
    #region Types

    private sealed record BringBackRequest(string? Topic, IReadOnlyList<string> TopicTerms, LocalTimeWindow? Window);

    private sealed record ClassifiedRecovery(List<LocalRecord> Confirmed, List<LocalRecord> Possible);

    #endregion

    #region Static Variables

    private const int MaximumHistoryOpens = 6;

    [GeneratedRegex(
        @"^(?:bring\s+back|restore|reopen|recover|pull\s+up|get\s+back|open\s+back\s+up|resume)\b(?<rest>.*)$",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex BringBackPrefix();

    [GeneratedRegex(
        @"^(?:everything|all(?:\s+of)?(?:\s+the|\s+my)?|my|the|what)?\s*(?:(?:tabs?|pages?|work|session|stuff|windows?)\s+)?(?:(?:that\s+)?(?:i|we)\s+(?:was|were|had)\s+(?:working\s+on|looking\s+at|reading|using|open)|(?:i|we)\s+(?:closed|archived|had\s+open))?\s*(?:for|on|about|related\s+to|from|in)?\s*",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex BringBackFiller();

    [GeneratedRegex(
        @"\s+(?:tabs?|pages?|work|session|stuff|project|workspace)$",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex TrailingWorkNoun();

    private static readonly HashSet<string> WorkContextWords = new(StringComparer.OrdinalIgnoreCase) {
        "draft", "review", "plan", "spec", "docs", "doc", "documentation", "guide", "budget", "notes", "note",
        "quiz", "learning", "lesson", "course", "study", "issue", "issues", "pull", "pr", "roadmap", "kickoff",
        "api", "architecture", "dashboard", "repo", "repository", "workspace", "project", "proposal", "design",
        "sprint", "meeting", "report", "sheet", "deck", "slides", "task", "ticket", "milestone", "launch",
        "pricing", "contract", "invoice", "brief", "outline", "summary", "research", "homework", "assignment",
    };

    private static readonly HashSet<string> NonProjectCollisionWords = new(StringComparer.OrdinalIgnoreCase) {
        "movies", "movie", "cinema", "film", "films", "tv", "television", "channel", "network", "classic",
        "radio", "music", "album", "song", "songs", "lyrics", "restaurant", "restaurants", "reservation",
        "reservations", "menu", "recipe", "recipes", "weather", "sports", "scores", "horoscope", "shopping",
    };

    #endregion

    #region Actions - Recovery Parsing

    private static readonly string[] RecoveryWorkKeywords = ["everything", "working on", "tabs", "work", "project"];

    private static BringBackRequest? TryParseBringBack(string text, DateTimeOffset now, TimeZoneInfo zone) {
        var match = BringBackPrefix().Match(text);
        if (!match.Success) return null;
        string rawRest = match.Groups["rest"].Value.Trim();
        if (ShouldDeferBringBackToCommandOrMedia(text, rawRest)) return null;

        var window = LocalTimeWindow.Extract(rawRest, now, zone);
        string withoutWindow = (window?.Remainder ?? rawRest).Trim();
        string cleaned = BringBackFiller().Replace(withoutWindow, "").Trim();
        cleaned = TrailingWorkNoun().Replace(cleaned, "").Trim(' ', '?', '.', '!', '"', '\'');
        var terms = Tokenize(cleaned).Where(word => !StopWords.Contains(word)).Distinct(StringComparer.OrdinalIgnoreCase).ToList();
        string? topic = terms.Count > 0 ? cleaned : null;
        if (topic is null && window is null && rawRest.Length < 4) return null;
        return new(topic, terms, window);
    }

    private static bool ShouldDeferBringBackToCommandOrMedia(string text, string rawRest) {
        // Let built-in "Reopen Closed Tab" command stay on the fast command path.
        if (rawRest.Equals("closed tab", StringComparison.OrdinalIgnoreCase)
            || rawRest.Equals("last tab", StringComparison.OrdinalIgnoreCase))
            return true;
        // Let media "resume <show>" stay on MediaFinder unless the query asks for
        // tabs/work/everything/project recovery.
        bool mediaPrefix = text.StartsWith("resume", StringComparison.OrdinalIgnoreCase)
            || text.StartsWith("pull up ", StringComparison.OrdinalIgnoreCase);
        return mediaPrefix && !RecoveryWorkKeywords.Any(keyword => rawRest.Contains(keyword, StringComparison.OrdinalIgnoreCase));
    }

    #endregion

    #region Actions - Recovery Resolution

    private static PaletteAnswer ResolveBringBack(PaletteContext context, BringBackRequest request) {
        if (context.Space is null) {
            return PrivateAnswer([new(PaletteSection.Card, [NoteRow("Current Space is locked",
                "Unlock this Space to inspect or restore its tabs and history.")])]);
        }
        if (!HasAnySearchableSource(context)) {
            return PrivateAnswer([new(PaletteSection.Card, [NoteRow("Local sources are turned off",
                "Turn on Open Tabs, Saved, History, or Archived Tabs in Settings → Command Bar to recover tabs.")])]);
        }
        if (request.Topic is null && !context.Preferences.Offers(PaletteSource.ArchivedTabs))
            return PrivateAnswer([new(PaletteSection.Card, [NoteRow("Archived Tabs is off",
                "Turn on Archived Tabs in Command Bar settings to see closed groups.")])]);
        if (request.Topic is null) return ResolveAmbiguousBringBack(context, request.Window);

        var terms = request.TopicTerms;
        bool HistoryMatchesAll(HistoryEntryState entry) {
            for (int index = 0; index < terms.Count; index++)
                if (!RawContainsTerm(entry, terms[index])) return false;
            return true;
        }
        var records = CollectRecords(context, includeArchived: true, request.Window, includeShownTab: true,
            historyFilter: HistoryMatchesAll);
        var matched = MatchTopicRecords(records, terms);
        if (matched.Count == 0) {
            string when = request.Window is { } window ? $" {window.Label}" : "";
            return PrivateAnswer([new(PaletteSection.Card, [NoteRow(
                $"No “{request.Topic}” tabs or history found{when}",
                $"Checked enabled local sources in {SpaceLabel(context)}",
                "Nothing in this Space matched that topic. Other Spaces and locked Spaces are never searched automatically.")])]);
        }
        var classified = ClassifyProjectMatches(matched, terms);
        return BuildRecoveryAnswer(context, request.Topic, classified);
    }

    private static List<LocalRecord> MatchTopicRecords(List<LocalRecord> records, IReadOnlyList<string> terms) {
        List<(LocalRecord Record, int Score)> hits = [];
        foreach (var record in records) {
            int score = 0;
            bool allMatched = true;
            foreach (var term in terms) {
                int hit = MatchTerm(term, record);
                if (hit == 0) {
                    allMatched = false;
                    break;
                }
                score += hit;
            }
            if (allMatched) hits.Add((record, score));
        }
        return [.. hits.OrderBy(item => item.Record.Priority)
            .ThenByDescending(item => item.Score)
            .ThenByDescending(item => item.Record.Timestamp)
            .Select(item => item.Record)];
    }

    /// Separates stronger grouped/work-context matches from bare same-word
    /// collisions (such as an unrelated media/entertainment page sharing one
    /// word) so same-word collisions are never grouped as a confirmed project
    /// or automatically included in a batch restore.
    private static ClassifiedRecovery ClassifyProjectMatches(List<LocalRecord> matched, IReadOnlyList<string> topicTerms) {
        var topicSet = new HashSet<string>(topicTerms, StringComparer.OrdinalIgnoreCase);
        var hostCounts = matched.Where(item => item.Text.Host.Length > 0)
            .GroupBy(item => item.Text.Host, StringComparer.OrdinalIgnoreCase)
            .ToDictionary(group => group.Key, group => group.Count(), StringComparer.OrdinalIgnoreCase);
        var secondaryCounts = CountSecondaryTokens(matched, topicSet);

        List<LocalRecord> confirmed = [];
        List<LocalRecord> possible = [];
        foreach (var record in matched) {
            bool inMatchingFolder = record.FolderPath is { Length: > 0 } folder
                && topicTerms.All(term => ContainsWordStart(folder, term, wholeWord: term.Length <= 2));
            bool sharesHost = record.Text.Host.Length > 0 && hostCounts.GetValueOrDefault(record.Text.Host) >= 2;
            var tokens = Tokenize(record.Text.Title);
            bool hasWorkCue = tokens.Any(token => WorkContextWords.Contains(token))
                || record.Text.PathSegments.Any(segment => Tokenize(segment).Any(token => WorkContextWords.Contains(token)));
            bool hasCollisionCue = tokens.Any(token => NonProjectCollisionWords.Contains(token));
            bool sharesSecondary = tokens.Any(token => token.Length >= 3 && !StopWords.Contains(token)
                && !topicSet.Contains(token) && secondaryCounts.GetValueOrDefault(Stem(token)) >= 2);

            if (inMatchingFolder || (!hasCollisionCue && (hasWorkCue || sharesHost || sharesSecondary)))
                confirmed.Add(record);
            else
                possible.Add(record);
        }
        return new(confirmed, possible);
    }

    private static Dictionary<string, int> CountSecondaryTokens(List<LocalRecord> records, HashSet<string> topicSet) {
        Dictionary<string, int> counts = new(StringComparer.OrdinalIgnoreCase);
        foreach (var record in records) {
            var unique = Tokenize(record.Text.Title)
                .Where(token => token.Length >= 3 && !StopWords.Contains(token) && !topicSet.Contains(token))
                .Select(Stem)
                .Distinct(StringComparer.OrdinalIgnoreCase);
            foreach (var token in unique) counts[token] = counts.GetValueOrDefault(token) + 1;
        }
        return counts;
    }

    private static PaletteAnswer BuildRecoveryAnswer(PaletteContext context, string topic,
        ClassifiedRecovery classified) {
        var confirmed = classified.Confirmed;
        var possible = classified.Possible;
        var alreadyOpen = confirmed.Where(item => item.Kind is LocalRecordKind.OpenTab or LocalRecordKind.PinnedTab or LocalRecordKind.SavedTab).ToList();
        var archived = confirmed.Where(item => item.Kind == LocalRecordKind.ArchivedTab && item.SubjectId is not null)
            .Take(10).ToList();
        var history = confirmed.Where(item => item.Kind == LocalRecordKind.History && item.Url is not null).Take(Math.Min(MaximumHistoryOpens, 10 - archived.Count)).ToList();
        List<PaletteGroup> groups = [];

        int restoreCount = archived.Count + history.Count;
        string collisionNote = possible.Count > 0
            ? $" · {possible.Count} other same-word {(possible.Count == 1 ? "match" : "matches")} kept separate"
            : "";

        if (restoreCount > 0) {
            Guid[] archivedIds = [.. archived.Select(item => item.SubjectId!.Value)];
            string[] historyUrls = [.. history.Select(item => item.Url!)];
            string actionTitle = $"Restore {restoreCount} {topic} {(restoreCount == 1 ? "tab" : "tabs")}";
            string actionSubtitle = RecoverySummary(archived.Count, history.Count, alreadyOpen.Count) + collisionNote;
            var batch = new PaletteBatchAction(topic, archivedIds, historyUrls, AlreadyOpenCount: alreadyOpen.Count);
            groups.Add(new(PaletteSection.Card, [NoteRow(
                $"Bring back {topic}?", actionSubtitle,
                "Choose Restore to open these tabs. You can undo this.")]));
            groups.Add(new(PaletteSection.Actions,
                [PaletteRow.Of(PaletteRowKind.RestoreSet, actionTitle, actionSubtitle, batchAction: batch, keepsDetail: true)]));
        } else if (alreadyOpen.Count > 0) {
            string title = possible.Count > 0
                ? $"{alreadyOpen.Count} likely {topic} work {(alreadyOpen.Count == 1 ? "tab is" : "tabs are")} already open"
                : $"{alreadyOpen.Count} matching {topic} {(alreadyOpen.Count == 1 ? "tab is" : "tabs are")} already open";
            string subtitle = possible.Count > 0
                ? $"{possible.Count} other same-word {(possible.Count == 1 ? "match" : "matches")} kept separate — select individually below."
                : $"Select any tab below to switch to it in {SpaceLabel(context)}.";
            groups.Add(new(PaletteSection.Card, [NoteRow(title, subtitle)]));
        } else {
            groups.Add(new(PaletteSection.Card, [NoteRow(
                $"Found {possible.Count} same-word {(possible.Count == 1 ? "match" : "matches")} for “{topic}”",
                "Shared words don’t confirm a project. Select any item below individually.")]));
        }

        var inspectable = archived.Concat(history).Concat(alreadyOpen.Where(item => !item.IsShownTab))
            .Select(item => EvidenceRow(item, context))
            .Concat(possible.Where(item => !item.IsShownTab).Select(item => EvidenceRow(item, context, notePrefix: "Same-word match")))
            .Take(10)
            .ToList();
        if (inspectable.Count > 0) groups.Add(new(PaletteSection.Results, inspectable));
        return PrivateAnswer(groups);
    }

    private static PaletteAnswer ResolveAmbiguousBringBack(PaletteContext context, LocalTimeWindow? window) {
        var space = context.Space!;
        var batches = space.ArchivedTabs
            .Where(archived => !archived.Tab.IsStartPage && (window is null || window.Contains(archived.ArchivedAt)))
            .GroupBy(archived => archived.ArchivedAt)
            .OrderByDescending(group => group.Key)
            .Take(4)
            .ToList();
        if (batches.Count == 0) {
            return PrivateAnswer([new(PaletteSection.Card, [NoteRow("No archived tabs to bring back",
                $"Name a project or topic to search enabled local sources in {SpaceLabel(context)}.")])]);
        }
        List<PaletteRow> choices = [];
        foreach (var batch in batches) {
            var tabs = batch.Select(item => item.Tab).ToList();
            string time = LocalTimeWindow.FormatEvidence(batch.Key, context.Now, context.Zone);
            string preview = string.Join(", ", tabs.Take(3).Select(tab => tab.DisplayTitle));
            if (tabs.Count > 3) preview += $", +{tabs.Count - 3} more";
            Guid[] ids = [.. tabs.Select(tab => tab.Id)];
            choices.Add(PaletteRow.Of(PaletteRowKind.RestoreSet,
                $"Restore {tabs.Count} {(tabs.Count == 1 ? "tab" : "tabs")} from {time}",
                preview, batchAction: new(time, ids, []), keepsDetail: true));
        }
        List<PaletteGroup> groups = [
            new(PaletteSection.Card, [NoteRow("Choose what to bring back",
                "Pick a recent closed set below, or name a project to search local history.")]),
            new(PaletteSection.Results, choices),
        ];
        return PrivateAnswer(groups);
    }

    private static string RecoverySummary(int archivedCount, int historyCount, int alreadyOpenCount) {
        List<string> parts = [];
        if (archivedCount > 0) parts.Add($"{archivedCount} archived");
        if (historyCount > 0) parts.Add($"{historyCount} from history");
        if (alreadyOpenCount > 0) parts.Add($"{alreadyOpenCount} already open");
        return string.Join(" · ", parts);
    }

    #endregion
}
