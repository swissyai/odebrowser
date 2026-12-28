using System.Text.RegularExpressions;

using OdeCore.Contracts;

namespace OdeCore.Domain;

#region Types

internal enum LocalRecordKind { OpenTab, PinnedTab, SavedTab, ArchivedTab, History }

/// One locally available item in the current unlocked Space, used for
/// conversational re-finding, project recovery, and comparison clustering.
internal sealed record LocalRecord(LocalRecordKind Kind, PlaceText Text, DateTimeOffset Timestamp, string DisplayTitle,
    Guid? TabId, Guid? SubjectId, string? Url, string? FolderPath, bool IsShownTab) {
    #region Variables

    public int Priority => Kind switch {
        LocalRecordKind.OpenTab => 0,
        LocalRecordKind.PinnedTab => 1,
        LocalRecordKind.SavedTab => 2,
        LocalRecordKind.ArchivedTab => 3,
        _ => 4,
    };

    #endregion
}

#endregion

/// Local-first natural-language Command Bar requests over the current Space's
/// real tabs, saved folders, archive, history, and workspace Spaces:
/// conversational re-finding, time-windowed lookup, project recovery,
/// comparison clustering, explicit Space/identity opening, and previewed
/// reversible tab cleanup. Never contacts remote providers, never reads
/// locked or other Spaces' browsing data, never mutates on type, respects
/// disabled Command Bar source preferences, and always marks recognized
/// personal prompts and prefixes `KeepsQueryPrivate = true`.
internal static partial class LocalIntent {
    #region Static Variables

    private const string HideOthers = "hide other tabs";
    private const string HideTheOthers = "hide the other tabs";

    private static readonly string[] RecognizableLocalPrefixes = [
        HideOthers, HideTheOthers,
        "put away", "archive tab", "archive all", "archive everything", "archive unrelated", "archive my",
        "stash tab", "stash all", "stash everything", "stash unrelated", "tidy tab", "tidy up", "tidy unrelated",
        "clean up tab", "clean up everything", "clean up unrelated", "keep only ",
        "bring back", "reopen my", "reopen all", "reopen everything", "restore my", "restore all", "restore everything",
        "restore tab", "recover my", "recover tab", "recover everything", "open back up",
        "pull up my", "pull up that", "pull up the", "get back my", "get back everything",
        "open this", "reopen this", "open current", "open the current", "reopen current", "reopen the current",
        "switch this", "move this tab", "move this site", "move this page",
        "show me the", "show me my", "show me that", "find that ", "find my ",
        "where is that", "where's that", "what was that", "what's that",
    ];

    private static readonly string[] ThatTargetPrefixes = [
        "page", "site", "tab", "link", "alternative", "option", "three", "two", "comparison",
    ];

    private static readonly string[] TheTargetPrefixes = [
        "three", "alternative", "option", "comparison",
    ];

    [GeneratedRegex(
        @"^(?:use|switch\s+to)\s+(?:my|the)\s+.+\b(?:identity|profile|space)\b",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex IdentitySwitchPrefix();

    private static readonly HashSet<string> StopWords = new(StringComparer.OrdinalIgnoreCase) {
        "a", "an", "the", "that", "this", "these", "those", "my", "our", "your", "i", "me", "we", "you",
        "was", "were", "is", "are", "am", "be", "been", "had", "have", "has", "did", "do", "does",
        "about", "on", "of", "for", "with", "from", "to", "in", "at", "by", "into", "around", "during", "through",
        "and", "or", "but", "as", "it", "its", "some", "any", "all", "everything", "stuff", "thing", "things",
        "page", "pages", "site", "sites", "tab", "tabs", "link", "links", "website", "websites",
        "reading", "read", "looking", "look", "viewing", "view", "checking", "checked", "check", "visiting",
        "visited", "opened", "open", "saw", "seen", "found", "find", "show", "get", "working", "worked", "work",
        "closed", "close", "using", "used", "back", "up", "here", "there", "where", "what", "which", "who",
    };

    #endregion

    #region Actions - Answering

    /// Answers `query` locally when it expresses a recognized personal
    /// re-finding, recovery, comparison, identity-opening, or cleanup request;
    /// returns null for ordinary navigation, commands, and web searches so they
    /// stay on the fast existing path.
    public static PaletteAnswer? Answer(PaletteContext context, PaletteQuery query) {
        string text = query.Text;
        if (!MayBeLocalIntent(text)) return null;
        if (TryParseOpenInSpace(text) is { } openInSpace) return ResolveOpenInSpace(context, openInSpace);
        if (TryParsePutAway(text) is { } putAway) return ResolvePutAway(context, putAway);
        // A request to hide tabs temporarily does not authorize archiving them.
        if (text.StartsWith(HideOthers, StringComparison.OrdinalIgnoreCase)
            || text.StartsWith(HideTheOthers, StringComparison.OrdinalIgnoreCase))
            return PrivateAnswer([new(PaletteSection.Card, [NoteRow("Your tabs are still open",
                "Ode can’t hide tabs temporarily. Type “put away unrelated tabs” to preview what would be archived.")])]);
        if (TryParseBringBack(text, context.Now, context.Zone) is { } bringBack)
            return ResolveBringBack(context, bringBack);
        if (TryParseComparison(text, context.Now, context.Zone) is { } comparison)
            return ResolveComparison(context, comparison);
        if (TryParseRefind(text, context.Now, context.Zone) is { } refind)
            return ResolveRefind(context, refind);
        return null;
    }

    /// Resting card shown immediately after entering the `@local` private scope.
    public static PaletteAnswer PrivateScopeRestingAnswer(PaletteContext context) {
        string subtitle = context.Space is null
            ? "Current Space is locked. Unlock it to search local tabs and history privately."
            : $"Search enabled sources in {SpaceLabel(context)} without web suggestions.";
        return PrivateAnswer([new(PaletteSection.Card, [NoteRow("Private local search", subtitle)])]);
    }

    /// Honest empty card inside the `@local` private scope when no enabled
    /// local source matched.
    public static PaletteAnswer PrivateScopeEmptyAnswer(PaletteContext context, PaletteQuery query) {
        string subtitle = HasAnySearchableSource(context)
            ? $"Checked enabled sources in {SpaceLabel(context)} without a web search."
            : "Local Command Bar sources are turned off in Settings → Command Bar.";
        return PrivateAnswer([new(PaletteSection.Results, [NoteRow($"No local matches for “{query.Text}”", subtitle)])]);
    }

    /// Whether `text` is a recognized personal/conversational Command Bar
    /// prompt or recognizable local-intent prefix that must stay private
    /// (no search suggestions, no web lookup, and no habit learning).
    public static bool KeepsPrivate(string text) {
        // Delay opt-in suggestions while the text could still become a local
        // command. As soon as an ordinary query diverges, suggestions resume.
        if (text.Length == 0) return false;
        if (text.Length <= 24) {
            foreach (var prefix in RecognizableLocalPrefixes)
                if (prefix.StartsWith(text, StringComparison.OrdinalIgnoreCase)) return true;
            if ("that ".StartsWith(text, StringComparison.OrdinalIgnoreCase)
                || "the ".StartsWith(text, StringComparison.OrdinalIgnoreCase)) return true;
        }
        if (MatchesDemonstrativeArtifactPrefix(text)) return true;
        if (!MayBeLocalIntent(text)) return false;
        if (IsRecognizableLocalPrefix(text)) return true;
        var now = DateTimeOffset.UtcNow;
        var zone = TimeZoneInfo.Utc;
        return TryParseOpenInSpace(text) is not null
            || TryParsePutAway(text) is not null
            || TryParseBringBack(text, now, zone) is not null
            || TryParseComparison(text, now, zone) is not null
            || TryParseRefind(text, now, zone) is not null;
    }

    /// Fast O(n) pre-check so short single-word queries and secrets skip all
    /// natural-language parsing immediately.
    private static bool MayBeLocalIntent(string text) {
        if (text.Length < 6 || SecretText.Looks(text)) return false;
        foreach (char ch in text)
            if (char.IsWhiteSpace(ch)) return true;
        return false;
    }

    /// Recognizes unambiguous natural-language local-intent prefixes while the
    /// person is still typing, suppressing background search suggestions and
    /// web lookups without affecting ordinary explicit web searches.
    private static bool IsRecognizableLocalPrefix(string text) {
        string trimmed = text.TrimStart();
        if (trimmed.Length < 7) return false;
        foreach (var prefix in RecognizableLocalPrefixes)
            if (trimmed.StartsWith(prefix, StringComparison.OrdinalIgnoreCase)) return true;
        if (IdentitySwitchPrefix().IsMatch(trimmed) || PersonalRecallClause().IsMatch(trimmed)) return true;
        return false;
    }

    private static bool MatchesDemonstrativeArtifactPrefix(string trimmed) {
        string? afterPrefix = trimmed.StartsWith("that ", StringComparison.OrdinalIgnoreCase) ? trimmed[5..].TrimStart()
            : trimmed.StartsWith("the ", StringComparison.OrdinalIgnoreCase) ? trimmed[4..].TrimStart() : null;
        if (afterPrefix is null || afterPrefix.Length == 0) return false;
        int end = 0;
        while (end < afterPrefix.Length && char.IsLetter(afterPrefix[end])) end++;
        if (end == 0 || (end < 3 && end != afterPrefix.Length)) return false;
        string secondWord = afterPrefix[..end];
        if (LocalArtifactKind.MatchesAnyPrefix(secondWord)) return true;
        var targets = trimmed.StartsWith("that ", StringComparison.OrdinalIgnoreCase) ? ThatTargetPrefixes : TheTargetPrefixes;
        foreach (var target in targets)
            if (target.StartsWith(secondWord, StringComparison.OrdinalIgnoreCase)) return true;
        return false;
    }

    #endregion

    #region Actions - Records & Rows

    /// Whether at least one local record source is enabled in preferences.
    private static bool HasAnySearchableSource(PaletteContext context) =>
        context.Preferences.Offers(PaletteSource.OpenTabs)
        || context.Preferences.Offers(PaletteSource.Saved)
        || context.Preferences.Offers(PaletteSource.History)
        || context.Preferences.Offers(PaletteSource.ArchivedTabs);

    /// Collects locally available records from the current unlocked Space ONLY,
    /// respecting enabled `PalettePreferences` sources, deduplicated by place
    /// (existing open tab beats saved, archived, history). Scans ALL eligible
    /// history (no 2,500-entry cutoff) using `window` and `historyFilter` BEFORE
    /// constructing `PlaceText`.
    private static List<LocalRecord> CollectRecords(PaletteContext context, bool includeArchived, LocalTimeWindow? window = null,
        bool includeShownTab = false, Func<HistoryEntryState, bool>? historyFilter = null) {
        if (context.Space is not { } space) return [];
        bool offersOpen = context.Preferences.Offers(PaletteSource.OpenTabs);
        bool offersSaved = context.Preferences.Offers(PaletteSource.Saved);
        bool offersHistory = context.Preferences.Offers(PaletteSource.History);
        bool offersArchived = includeArchived && context.Preferences.Offers(PaletteSource.ArchivedTabs);
        var tree = space.Folders.Count > 0 ? new FolderTree(space.Folders) : null;
        List<LocalRecord> raw = [];
        if (offersOpen || offersSaved)
            CollectTabRecords(context, space, tree, window, includeShownTab, offersOpen, offersSaved, raw);
        if (offersArchived) CollectArchivedRecords(space, tree, window, raw);
        if (offersHistory)
            CollectHistoryRecords(context, space, tree, window, includeShownTab, offersOpen, offersSaved, historyFilter, raw);
        return DeduplicateByPlace(raw);
    }

    private static void CollectTabRecords(PaletteContext context, SpaceState space, FolderTree? tree, LocalTimeWindow? window,
        bool includeShownTab, bool offersOpen, bool offersSaved, List<LocalRecord> target) {
        foreach (var tab in space.Tabs) {
            if (tab.IsStartPage) continue;
            bool isDurable = tab.Placement.IsDurable;
            if (isDurable ? !offersSaved : !offersOpen) continue;
            bool isShown = tab.Id == context.ShownTabId;
            if (isShown && !includeShownTab) continue;
            if (window is not null && !window.Contains(tab.LastActivatedAt)) continue;
            var kind = tab.Placement == TabPlacement.Pinned ? LocalRecordKind.PinnedTab
                : tab.Placement == TabPlacement.Saved ? LocalRecordKind.SavedTab : LocalRecordKind.OpenTab;
            string? folderPath = tab.FolderId is { } folderId && tree is not null ? tree.PathTitle(folderId) : null;
            target.Add(new(kind, PlaceText.Of(tab), tab.LastActivatedAt, tab.DisplayTitle, tab.Id, SubjectId: null,
                tab.SavedAddress ?? tab.Url, folderPath, isShown));
        }
    }

    private static void CollectArchivedRecords(SpaceState space, FolderTree? tree, LocalTimeWindow? window, List<LocalRecord> target) {
        foreach (var archived in space.ArchivedTabs) {
            if (archived.Tab.IsStartPage) continue;
            var stamp = archived.ArchivedAt;
            if (window is not null && !window.Contains(stamp) && !window.Contains(archived.Tab.LastActivatedAt)) continue;
            var bestStamp = window is not null && !window.Contains(stamp) ? archived.Tab.LastActivatedAt : stamp;
            string? folderPath = archived.Tab.FolderId is { } folderId && tree is not null ? tree.PathTitle(folderId) : null;
            target.Add(new(LocalRecordKind.ArchivedTab, PlaceText.Of(archived.Tab), bestStamp, archived.Tab.DisplayTitle,
                TabId: null, SubjectId: archived.Tab.Id, archived.Tab.SavedAddress ?? archived.Tab.Url, folderPath,
                IsShownTab: false));
        }
    }

    private static void CollectHistoryRecords(PaletteContext context, SpaceState space, FolderTree? tree,
        LocalTimeWindow? window, bool includeShownTab, bool offersOpen, bool offersSaved,
        Func<HistoryEntryState, bool>? historyFilter, List<LocalRecord> target) {
        Dictionary<string, TabState>? liveTabsByPlace = null;
        bool checkLive = window is not null && (offersOpen || offersSaved);
        foreach (var entry in space.History) {
            if (window is not null && !window.Contains(entry.LastVisitedAt)) continue;
            if (historyFilter is not null && !historyFilter(entry)) continue;
            var text = PlaceText.Of(entry);
            if (checkLive && text.Place is { } place) {
                liveTabsByPlace ??= LiveTabsByPlace(space, context.ShownTabId, includeShownTab, offersOpen, offersSaved);
                if (liveTabsByPlace.TryGetValue(place, out var liveTab)) {
                    target.Add(LiveTabRecord(liveTab, entry.LastVisitedAt, tree, context.ShownTabId));
                    continue;
                }
            }
            string title = entry.Title.Length > 0 ? entry.Title : text.SpelledHost ?? entry.Url;
            target.Add(new(LocalRecordKind.History, text, entry.LastVisitedAt, title, TabId: null, SubjectId: entry.Id,
                entry.Url, FolderPath: null, IsShownTab: false));
        }
    }

    private static LocalRecord LiveTabRecord(TabState liveTab, DateTimeOffset visitedAt, FolderTree? tree, Guid? shownTabId) {
        var kind = liveTab.Placement == TabPlacement.Pinned ? LocalRecordKind.PinnedTab
            : liveTab.Placement == TabPlacement.Saved ? LocalRecordKind.SavedTab : LocalRecordKind.OpenTab;
        string? folderPath = liveTab.FolderId is { } folderId && tree is not null ? tree.PathTitle(folderId) : null;
        return new(kind, PlaceText.Of(liveTab), visitedAt, liveTab.DisplayTitle, liveTab.Id,
            SubjectId: null, liveTab.SavedAddress ?? liveTab.Url, folderPath, liveTab.Id == shownTabId);
    }

    private static Dictionary<string, TabState> LiveTabsByPlace(SpaceState space, Guid? shownTabId, bool includeShownTab,
        bool offersOpen, bool offersSaved) {
        Dictionary<string, TabState> map = new(StringComparer.Ordinal);
        foreach (var tab in space.Tabs) {
            if (tab.IsStartPage || (!includeShownTab && tab.Id == shownTabId)) continue;
            if (tab.Placement.IsDurable ? !offersSaved : !offersOpen) continue;
            if (PlaceText.Of(tab).Place is { } place) map.TryAdd(place, tab);
        }
        return map;
    }

    private static List<LocalRecord> DeduplicateByPlace(List<LocalRecord> raw) {
        var seen = new HashSet<string>(StringComparer.Ordinal);
        List<LocalRecord> kept = [];
        foreach (var record in raw.OrderBy(item => item.Priority).ThenByDescending(item => item.Timestamp)) {
            if (record.Text.Place is { } place && !seen.Add(place)) continue;
            kept.Add(record);
        }
        return kept;
    }

    /// Zero-allocation check whether raw history title or URL contains `term`
    /// or its 4+ char stem, used before constructing `PlaceText`.
    private static bool RawContainsTerm(HistoryEntryState entry, string term) {
        if (entry.Title.Contains(term, StringComparison.OrdinalIgnoreCase)
            || entry.Url.Contains(term, StringComparison.OrdinalIgnoreCase))
            return true;
        string stem = Stem(term);
        return stem != term && stem.Length >= 4
            && (entry.Title.Contains(stem, StringComparison.OrdinalIgnoreCase)
                || entry.Url.Contains(stem, StringComparison.OrdinalIgnoreCase));
    }

    /// Builds a visible PaletteRow with inspectable domain + local time evidence.
    private static PaletteRow EvidenceRow(LocalRecord record, PaletteContext context, bool showTime = true,
        string? notePrefix = null) {
        string host = record.Text.Host.Length > 0 ? record.Text.Host : (record.Text.SpelledHost ?? "");
        string time = showTime ? LocalTimeWindow.FormatEvidence(record.Timestamp, context.Now, context.Zone) : "";
        string folderPrefix = record.FolderPath is { Length: > 0 } folder ? $"{folder} · " : "";
        string labelPrefix = notePrefix is { Length: > 0 } note ? $"{note} · " : "";
        string detail = JoinParts(labelPrefix + folderPrefix + host, time);
        return record.Kind switch {
            LocalRecordKind.OpenTab => PaletteRow.Of(PaletteRowKind.Tab, record.DisplayTitle, detail, tab: record.TabId,
                keepsDetail: true),
            LocalRecordKind.PinnedTab => PaletteRow.Of(PaletteRowKind.PinnedTab, record.DisplayTitle, detail, tab: record.TabId,
                keepsDetail: true),
            LocalRecordKind.SavedTab => PaletteRow.Of(PaletteRowKind.SavedTab, record.DisplayTitle, detail, tab: record.TabId,
                keepsDetail: true),
            LocalRecordKind.ArchivedTab => PaletteRow.Of(PaletteRowKind.ArchivedTab, record.DisplayTitle,
                JoinParts(labelPrefix + folderPrefix + host, showTime ? $"Archived · {time}" : "Archived"),
                subject: record.SubjectId, keepsDetail: true),
            _ => PaletteRow.Of(PaletteRowKind.History, record.DisplayTitle, detail, subject: record.SubjectId,
                address: record.Url, keepsDetail: true),
        };
    }

    private static PaletteRow NoteRow(string title, string subtitle, string? body = null, string? symbol = null) {
        var card = new PaletteCard(PaletteCardKind.LocalNote, title, subtitle, body, Value: null, Address: null, Term: null,
            Clock: null, Image: null, Credit: null, CreditAddress: null, License: null, LicenseAddress: null);
        return PaletteRow.Of(PaletteRowKind.Card, title, subtitle, symbol: symbol ?? PaletteCardKind.LocalNote.Symbol, card: card);
    }

    /// A recognized personal request has no web fallback, even when it finds nothing.
    private static PaletteAnswer PrivateAnswer(List<PaletteGroup> groups) {
        return new(groups, Completion: null, SuggestionAddress: null, OfferedSearch: null, OfferedScope: null,
            MatchingProviders: [], Entry: null, DefinitionTerm: null, WebLookup: null, TranslationLookup: null,
            GenerativeLookup: null, KeepsQueryPrivate: true);
    }

    #endregion

    #region Actions - Text Matching

    /// Splits `text` into lowercase alphanumeric tokens, stripping punctuation.
    private static List<string> Tokenize(string text) {
        List<string> words = [];
        int start = -1;
        for (int index = 0; index <= text.Length; index++) {
            bool isWord = index < text.Length && (char.IsLetterOrDigit(text[index]) || text[index] == '+' || text[index] == '#');
            if (isWord && start < 0) start = index;
            else if (!isWord && start >= 0) {
                words.Add(text[start..index].ToLowerInvariant());
                start = -1;
            }
        }
        return words;
    }

    /// Light, deterministic English suffix stemmer for content words (>= 5 chars)
    /// so "learning" matches "learn", "alternatives" matches "alternative", etc.,
    /// without mangling short terms like "ai", "go", or "ui".
    private static string Stem(string word) {
        if (word.Length < 5) return word;
        if (word.EndsWith("ing", StringComparison.Ordinal) && word.Length >= 6) return word[..^3];
        if (word.EndsWith("ies", StringComparison.Ordinal) && word.Length >= 6) return word[..^3] + "y";
        if (word.EndsWith("ed", StringComparison.Ordinal) && word.Length >= 5) return word[..^2];
        if (word.EndsWith("es", StringComparison.Ordinal) && word.Length >= 5) return word[..^2];
        if (word.EndsWith("s", StringComparison.Ordinal) && !word.EndsWith("ss", StringComparison.Ordinal)) return word[..^1];
        return word;
    }

    /// Scores how well one content term matches `record` (title, folder, host,
    /// path, query), preferring exact word-start matches and allowing safe
    /// stemmed prefix matches on longer words. Returns 0 when unmatched.
    private static int MatchTerm(string term, LocalRecord record) {
        int exact = MatchWordInPlace(term, record, exactWholeForShort: term.Length <= 2);
        if (exact > 0) return exact;
        string stem = Stem(term);
        if (stem == term || stem.Length < 4) return 0;
        int stemmed = MatchWordInPlace(stem, record, exactWholeForShort: false);
        return stemmed > 0 ? Math.Max(100, stemmed - 80) : 0;
    }

    private static int MatchWordInPlace(string needle, LocalRecord record, bool exactWholeForShort) {
        int best = 0;
        if (ContainsWordStart(record.Text.Title, needle, exactWholeForShort)) best = Math.Max(best, 500);
        if (record.FolderPath is { Length: > 0 } folder && ContainsWordStart(folder, needle, exactWholeForShort))
            best = Math.Max(best, 440);
        foreach (var label in record.Text.HostLabels)
            if (ContainsWordStart(label, needle, exactWholeForShort)) best = Math.Max(best, 450);
        foreach (var segment in record.Text.PathSegments)
            if (ContainsWordStart(segment, needle, exactWholeForShort)) best = Math.Max(best, 360);
        if (record.Text.Query.Length > 0 && ContainsWordStart(record.Text.Query, needle, exactWholeForShort))
            best = Math.Max(best, 260);
        return best;
    }

    private static bool ContainsWordStart(string haystack, string needle, bool wholeWord) {
        if (haystack.Length < needle.Length) return false;
        int index = haystack.IndexOf(needle, StringComparison.OrdinalIgnoreCase);
        while (index >= 0) {
            bool startOk = index == 0 || !char.IsLetterOrDigit(haystack[index - 1]);
            int end = index + needle.Length;
            bool endOk = !wholeWord || end == haystack.Length || !char.IsLetterOrDigit(haystack[end]);
            if (startOk && endOk) return true;
            index = haystack.IndexOf(needle, index + 1, StringComparison.OrdinalIgnoreCase);
        }
        return false;
    }

    private static string JoinParts(string first, string second) =>
        first.Length == 0 ? second : second.Length == 0 ? first : $"{first} · {second}";

    private static string SpaceLabel(PaletteContext context) =>
        context.Space?.Settings.Name is { Length: > 0 } name ? name : "this Space";

    #endregion
}
