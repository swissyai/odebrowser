using System.Text.RegularExpressions;

using OdeCore.Contracts;

namespace OdeCore.Domain;

internal static partial class LocalIntent {
    #region Types

    private sealed record ComparisonRequest(int? RequestedCount, IReadOnlyList<string> TopicTerms, LocalTimeWindow? Window);

    private sealed record ComparisonCluster(IReadOnlyList<LocalRecord> Items, int Score, DateTimeOffset Latest,
        IReadOnlyList<string> SharedTerms, string Key);

    #endregion

    #region Static Variables

    /// Maximum elapsed span of one comparison session window (bounded sliding
    /// window — never single-linkage chaining across unrelated periodic history).
    private static readonly TimeSpan ComparisonWindowSpan = TimeSpan.FromMinutes(30);

    private static readonly HashSet<string> ComparisonCues = new(StringComparer.OrdinalIgnoreCase) {
        "pricing", "plans", "plan", "compare", "comparison", "vs", "versus", "alternative", "alternatives",
        "features", "review", "reviews", "benchmark", "benchmarks", "specs", "overview", "demo",
        "enterprise", "solutions", "product", "products", "rates", "quote", "models", "buy", "option", "options",
    };

    private static readonly HashSet<string> ComparisonQueryWords = new(StringComparer.OrdinalIgnoreCase) {
        "alternative", "alternatives", "option", "options", "comparing", "compared", "compare",
        "evaluating", "evaluated", "evaluate", "shortlist", "candidate", "candidates", "vendor", "vendors",
        "tool", "tools", "competitor", "competitors", "choice", "choices", "two", "three", "four", "five",
        "2", "3", "4", "5",
    };

    private static readonly HashSet<string> ComparisonIgnoredTokens = new(StringComparer.OrdinalIgnoreCase) {
        "home", "index", "main", "new", "untitled", "page", "site", "web", "app", "com", "org", "net", "io",
        "example", "guide", "reference", "official", "welcome", "start", "default", "list",
    };

    private static readonly HashSet<string> SearchNoiseHosts = new(StringComparer.OrdinalIgnoreCase) {
        "google.com", "duckduckgo.com", "bing.com", "search.brave.com", "kagi.com", "ecosia.org", "startpage.com",
        "yahoo.com", "search.yahoo.com", "qwant.com",
    };

    [GeneratedRegex(
        @"\b(?<cue>alternatives?|options?|comparing|compared|evaluating|evaluated|shortlist|candidates?|vendors?|competitors?)\b",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex ComparisonCuePattern();

    [GeneratedRegex(
        @"\b(?<count>two|three|four|five|[2-5])\b",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex CountPattern();

    #endregion

    #region Actions - Comparison Parsing

    private static ComparisonRequest? TryParseComparison(string text, DateTimeOffset now, TimeZoneInfo zone) {
        if (!ComparisonCuePattern().IsMatch(text)) return null;
        var window = LocalTimeWindow.Extract(text, now, zone);
        bool hasPersonalCue = PersonalRecallClause().IsMatch(text)
            || RecallOpener().IsMatch(text)
            || text.StartsWith("show ", StringComparison.OrdinalIgnoreCase)
            || window is not null;
        if (!hasPersonalCue) return null;

        int? count = ParseCount(text);
        string subject = window?.Remainder ?? text;
        var topicTerms = Tokenize(subject)
            .Where(word => !StopWords.Contains(word) && !ComparisonQueryWords.Contains(word))
            .Distinct(StringComparer.OrdinalIgnoreCase)
            .ToList();
        return new(count, topicTerms, window);
    }

    private static int? ParseCount(string text) {
        var match = CountPattern().Match(text);
        if (!match.Success) return null;
        return match.Groups["count"].Value.ToLowerInvariant() switch {
            "2" or "two" => 2,
            "3" or "three" => 3,
            "4" or "four" => 4,
            "5" or "five" => 5,
            _ => null,
        };
    }

    #endregion

    #region Actions - Comparison Resolution

    private static PaletteAnswer ResolveComparison(PaletteContext context, ComparisonRequest request) {
        if (context.Space is null) {
            return PrivateAnswer([new(PaletteSection.Card, [NoteRow("Current Space is locked",
                "Unlock this Space to inspect its tabs and history.")])]);
        }
        if (!HasAnySearchableSource(context)) {
            return PrivateAnswer([new(PaletteSection.Card, [NoteRow("Local sources are turned off",
                "Turn on Open Tabs, Saved, or History in Settings → Command Bar to inspect comparison candidates.")])]);
        }
        var window = request.Window ?? DefaultComparisonWindow(context);
        string range = window.FormatRange(context.Now, context.Zone);
        Func<HistoryEntryState, bool>? topicFilter = request.TopicTerms.Count > 0
            ? entry => request.TopicTerms.Any(term => RawContainsTerm(entry, term))
            : null;
        var records = CollectRecords(context, includeArchived: true, window, includeShownTab: true,
                historyFilter: topicFilter)
            .Where(record => !IsSearchNoise(record))
            .ToList();
        var clusters = FindComparisonClusters(records, request);
        if (clusters.Count == 0) {
            string when = request.Window is { } explicitWindow ? $" {explicitWindow.Label}" : " recently";
            return PrivateAnswer([new(PaletteSection.Card, [NoteRow($"No comparison candidates found{when}",
                $"{range} · Checked enabled local sources in {SpaceLabel(context)}",
                "No cohesive multi-site comparison session matched this window. Ode never labels arbitrary recent visits as compared.")])]);
        }
        if (IsAmbiguous(clusters, request))
            return BuildAmbiguousComparisonAnswer(context, clusters, request, range);
        return BuildWinningComparisonAnswer(context, clusters[0], request, range);
    }

    /// Finds cohesive multi-host comparison clusters using bounded sliding
    /// windows (`ComparisonWindowSpan`), keeping only items that share real
    /// topic/evaluation tokens so unrelated nearby visits or periodic history
    /// noise can never glue into a false cluster.
    private static List<ComparisonCluster> FindComparisonClusters(List<LocalRecord> records, ComparisonRequest request) {
        var chronological = records.OrderBy(item => item.Timestamp).ToList();
        Dictionary<string, ComparisonCluster> bestByKey = new(StringComparer.OrdinalIgnoreCase);

        for (int start = 0; start < chronological.Count; start++) {
            var anchorTime = chronological[start].Timestamp;
            List<LocalRecord> slice = [chronological[start]];
            for (int next = start + 1; next < chronological.Count; next++) {
                if (chronological[next].Timestamp - anchorTime > ComparisonWindowSpan) break;
                slice.Add(chronological[next]);
            }
            if (slice.Count < 2) continue;
            foreach (var cluster in ExtractCohesiveClusters(slice, request)) {
                if (!bestByKey.TryGetValue(cluster.Key, out var existing) || cluster.Score > existing.Score)
                    bestByKey[cluster.Key] = cluster;
            }
        }
        return PruneSubsets([.. bestByKey.Values.OrderByDescending(cluster => cluster.Score).ThenByDescending(cluster => cluster.Latest)]);
    }

    private static IEnumerable<ComparisonCluster> ExtractCohesiveClusters(List<LocalRecord> slice, ComparisonRequest request) {
        var distinctByHost = slice
            .Where(record => record.Text.Host.Length > 0)
            .GroupBy(record => record.Text.Host, StringComparer.OrdinalIgnoreCase)
            .Select(group => group.OrderByDescending(EvaluationEvidenceScore).ThenBy(item => item.Priority)
                .ThenByDescending(item => item.Timestamp).First())
            .ToList();
        if (distinctByHost.Count < 2) yield break;

        if (request.TopicTerms.Count > 0) {
            distinctByHost = [.. distinctByHost.Where(item => request.TopicTerms.Any(term => MatchTerm(term, item) > 0))];
            if (distinctByHost.Count < 2) yield break;
        }

        var tokenSets = distinctByHost.Select(ComparisonTokens).ToList();
        foreach (var componentIndices in TokenConnectedComponents(tokenSets)) {
            if (componentIndices.Count < 2) continue;
            var groupItems = componentIndices.Select(idx => distinctByHost[idx]).ToList();
            if (ScoreCohesiveGroup(groupItems, request) is { } cluster) yield return cluster;
        }
    }

    private static List<List<int>> TokenConnectedComponents(List<HashSet<string>> tokenSets) {
        int count = tokenSets.Count;
        bool[] visited = new bool[count];
        List<List<int>> components = [];
        for (int start = 0; start < count; start++) {
            if (visited[start] || tokenSets[start].Count == 0) continue;
            List<int> component = [];
            Queue<int> queue = new();
            visited[start] = true;
            queue.Enqueue(start);
            while (queue.Count > 0) {
                int current = queue.Dequeue();
                component.Add(current);
                for (int other = 0; other < count; other++) {
                    if (visited[other] || !SharesAnyToken(tokenSets[current], tokenSets[other])) continue;
                    visited[other] = true;
                    queue.Enqueue(other);
                }
            }
            if (component.Count >= 2) components.Add(component);
        }
        return components;
    }

    private static bool SharesAnyToken(HashSet<string> left, HashSet<string> right) {
        foreach (var token in left)
            if (right.Contains(token)) return true;
        return false;
    }

    private static ComparisonCluster? ScoreCohesiveGroup(List<LocalRecord> groupItems, ComparisonRequest request) {
        var ordered = groupItems.OrderByDescending(EvaluationEvidenceScore).ThenBy(item => item.Timestamp).ToList();
        var selected = request.RequestedCount is { } desired && ordered.Count > desired
            ? ordered.Take(desired).ToList()
            : ordered;
        var sharedTerms = SharedTopicTerms(selected);
        int evalCuedHosts = selected.Count(item => EvaluationEvidenceScore(item) > 0);
        // Never label arbitrary visits as compared: require multi-token shared
        // subject cohesion OR shared topic + evaluation cues on multiple hosts.
        bool hasComparisonEvidence = sharedTerms.Count >= 2 || (sharedTerms.Count >= 1 && evalCuedHosts >= 2);
        if (!hasComparisonEvidence) return null;

        TimeSpan span = selected.Max(item => item.Timestamp) - selected.Min(item => item.Timestamp);
        int tightSpanBonus = span <= TimeSpan.FromMinutes(10) ? 200 : span <= TimeSpan.FromMinutes(20) ? 120 : 60;
        int universalSharedBonus = SharedByAllCount(selected) * 160;
        int score = sharedTerms.Count * 240 + evalCuedHosts * 180 + tightSpanBonus + universalSharedBonus;
        if (request.RequestedCount is { } target) {
            if (selected.Count == target) score += 320;
            else if (Math.Abs(selected.Count - target) == 1) score += 90;
        }
        string key = string.Join('|', selected.Select(item => item.Text.Host).OrderBy(host => host, StringComparer.OrdinalIgnoreCase));
        return new(selected, score, selected.Max(item => item.Timestamp), sharedTerms, key);
    }

    private static List<ComparisonCluster> PruneSubsets(List<ComparisonCluster> ranked) {
        List<ComparisonCluster> kept = [];
        foreach (var candidate in ranked) {
            var hosts = candidate.Items.Select(item => item.Text.Host).ToHashSet(StringComparer.OrdinalIgnoreCase);
            bool overlapsStronger = kept.Any(stronger =>
                stronger.Items.Count(item => hosts.Contains(item.Text.Host)) >= Math.Min(2, hosts.Count));
            if (!overlapsStronger) kept.Add(candidate);
        }
        return kept;
    }

    private static HashSet<string> ComparisonTokens(LocalRecord record) {
        HashSet<string> tokens = new(StringComparer.OrdinalIgnoreCase);
        foreach (var token in Tokenize(record.Text.Title))
            if (token.Length >= 3 && !StopWords.Contains(token) && !ComparisonIgnoredTokens.Contains(token))
                tokens.Add(Stem(token));
        foreach (var segment in record.Text.PathSegments)
            foreach (var token in Tokenize(segment))
                if (token.Length >= 3 && !StopWords.Contains(token) && !ComparisonIgnoredTokens.Contains(token))
                    tokens.Add(Stem(token));
        return tokens;
    }

    private static int EvaluationEvidenceScore(LocalRecord record) {
        int score = 0;
        foreach (var token in Tokenize(record.Text.Title))
            if (ComparisonCues.Contains(token)) score += 60;
        foreach (var segment in record.Text.PathSegments)
            foreach (var token in Tokenize(segment))
                if (ComparisonCues.Contains(token)) score += 90;
        return score;
    }

    private static List<string> SharedTopicTerms(List<LocalRecord> items) {
        Dictionary<string, int> hostCounts = new(StringComparer.OrdinalIgnoreCase);
        foreach (var item in items) {
            foreach (var token in ComparisonTokens(item))
                hostCounts[token] = hostCounts.GetValueOrDefault(token) + 1;
        }
        return [.. hostCounts.Where(pair => pair.Value >= 2).OrderByDescending(pair => pair.Value)
            .Select(pair => pair.Key).Take(4)];
    }

    private static int SharedByAllCount(List<LocalRecord> items) {
        if (items.Count < 2) return 0;
        Dictionary<string, int> hostCounts = new(StringComparer.OrdinalIgnoreCase);
        foreach (var item in items)
            foreach (var token in ComparisonTokens(item))
                hostCounts[token] = hostCounts.GetValueOrDefault(token) + 1;
        return hostCounts.Count(pair => pair.Value == items.Count);
    }

    private static bool IsAmbiguous(List<ComparisonCluster> clusters, ComparisonRequest request) {
        if (clusters.Count < 2) return false;
        int gap = clusters[0].Score - clusters[1].Score;
        if (request.RequestedCount is { } target && clusters[0].Items.Count == target && clusters[1].Items.Count != target)
            return false;
        return gap < 180;
    }

    private static PaletteAnswer BuildWinningComparisonAnswer(PaletteContext context,
        ComparisonCluster cluster, ComparisonRequest request, string range) {
        List<PaletteGroup> groups = [];
        var toRestoreIds = cluster.Items.Where(item => item.Kind == LocalRecordKind.ArchivedTab && item.SubjectId is not null)
            .Select(item => item.SubjectId!.Value).ToArray();
        var toOpenUrls = cluster.Items.Where(item => item.Kind == LocalRecordKind.History && item.Url is not null)
            .Select(item => item.Url!).ToArray();
        int alreadyOpen = cluster.Items.Count - toRestoreIds.Length - toOpenUrls.Length;
        string sites = string.Join(", ", cluster.Items.Select(item => item.Text.Host));
        string when = LocalTimeWindow.FormatEvidence(cluster.Latest, context.Now, context.Zone);
        bool fewerThanAsked = request.RequestedCount is { } asked && cluster.Items.Count < asked;

        if (toRestoreIds.Length + toOpenUrls.Length > 0) {
            string actionTitle = $"Open {cluster.Items.Count} comparison candidates";
            string detail = fewerThanAsked
                ? $"Found {cluster.Items.Count} of {request.RequestedCount} · {range} · {sites} · {when}"
                : $"{range} · {sites} · {when}";
            var batch = new PaletteBatchAction("comparison", toRestoreIds, toOpenUrls, AlreadyOpenCount: alreadyOpen);
            groups.Add(new(PaletteSection.Card, [NoteRow(
                fewerThanAsked
                    ? $"Found {cluster.Items.Count} of {request.RequestedCount} comparison candidates"
                    : $"{cluster.Items.Count} comparison candidates ({range})",
                $"{sites} · {when} · Select below to open")]));
            groups.Add(new(PaletteSection.Actions,
                [PaletteRow.Of(PaletteRowKind.RestoreSet, actionTitle, detail, batchAction: batch, keepsDetail: true)]));
        } else {
            string noteTitle = fewerThanAsked
                ? $"Found {cluster.Items.Count} of {request.RequestedCount} comparison candidates (already open)"
                : $"{cluster.Items.Count} comparison candidates are already open";
            groups.Add(new(PaletteSection.Card, [NoteRow(noteTitle, $"{range} · {sites} · {when}")]));
        }

        groups.Add(new(PaletteSection.Results, [.. cluster.Items.Select(item => EvidenceRow(item, context))]));
        return PrivateAnswer(groups);
    }

    private static PaletteAnswer BuildAmbiguousComparisonAnswer(PaletteContext context,
        List<ComparisonCluster> clusters, ComparisonRequest request, string range) {
        string when = request.Window is { } window ? $" {window.Label}" : "";
        List<PaletteRow> choices = [];
        foreach (var cluster in clusters.Take(4)) {
            string sites = string.Join(", ", cluster.Items.Select(item => item.Text.Host));
            string time = LocalTimeWindow.FormatEvidence(cluster.Latest, context.Now, context.Zone);
            var archivedIds = cluster.Items.Where(item => item.Kind == LocalRecordKind.ArchivedTab && item.SubjectId is not null)
                .Select(item => item.SubjectId!.Value).ToArray();
            var historyUrls = cluster.Items.Where(item => item.Kind == LocalRecordKind.History && item.Url is not null)
                .Select(item => item.Url!).ToArray();
            int alreadyOpen = cluster.Items.Count - archivedIds.Length - historyUrls.Length;
            choices.Add(PaletteRow.Of(PaletteRowKind.RestoreSet, sites,
                $"{cluster.Items.Count} candidates · {time}",
                batchAction: new(sites, archivedIds, historyUrls, AlreadyOpenCount: alreadyOpen), keepsDetail: true));
        }
        List<PaletteGroup> groups = [
            new(PaletteSection.Card, [NoteRow($"Found {choices.Count} comparison sessions{when}",
                $"{range} · Choose which set of candidates to open, or add a topic word.")]),
            new(PaletteSection.Results, choices),
        ];
        return PrivateAnswer(groups);
    }

    private static bool IsSearchNoise(LocalRecord record) {
        if (record.Text.Host.Length == 0) return true;
        if (!SearchNoiseHosts.Contains(record.Text.Host)) return false;
        return record.Text.PathSegments.Count == 0
            || record.Text.PathSegments[0].Equals("search", StringComparison.OrdinalIgnoreCase)
            || record.Text.Query.Contains("q=", StringComparison.OrdinalIgnoreCase);
    }

    private static LocalTimeWindow DefaultComparisonWindow(PaletteContext context) =>
        new("the past two weeks", context.Now.AddDays(-14), context.Now, EndInclusive: true, IsPartOfDay: false, Remainder: "");

    #endregion
}
