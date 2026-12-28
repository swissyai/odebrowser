using System.Text.RegularExpressions;

using OdeCore.Contracts;

namespace OdeCore.Domain;

internal static partial class LocalIntent {
    #region Types

    private sealed record PutAwayRequest(string? ExplicitProject);

    private sealed record ProjectAnchor(string Label, HashSet<string> Tokens, HashSet<string> Domains, HashSet<Guid> ProtectedTabIds);

    #endregion

    #region Static Variables

    [GeneratedRegex(
        @"^(?:put\s+away|archive|stash|clean\s+up|tidy|clear|close|hide|sweep)\s+(?:everything|all(?:\s+of)?(?:\s+the|\s+my)?(?:\s+open)?\s*tabs?|other\s+tabs?|the\s+other\s+tabs?|unrelated\s+tabs?|tabs?)\s+(?:that(?:'s|\s+is|\s+are)\s+)?(?:unrelated\s+to|not\s+related\s+to|not\s+about|outside(?:\s+of)?|except(?:\s+for)?|other\s+than)\s+(?<project>.+?)\s*[?.!]?$",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex PutAwayUnrelatedPattern();

    [GeneratedRegex(
        @"^(?:put\s+away|archive|stash|clean\s+up|tidy|close|hide|sweep)\s+(?:all\s+)?(?:unrelated|off-topic|non-project)\s+(?:open\s+)?(?:tabs?|pages?|everything)\s*[?.!]?$",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex PutAwayImplicitPattern();

    [GeneratedRegex(
        @"^(?:keep\s+only|focus\s+on)\s+(?<project>.+?)(?:\s+tabs?)?\s*[?.!]?$",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex KeepOnlyPattern();

    private static readonly HashSet<string> CurrentProjectPhrases = new(StringComparer.OrdinalIgnoreCase) {
        "my current project", "current project", "this project", "the current project",
        "my current work", "current work", "this work", "my project", "this", "what i'm working on",
        "what i am working on", "my current task", "this task",
    };

    private static readonly HashSet<string> SharedPlatformHosts = new(StringComparer.OrdinalIgnoreCase) {
        "github.com", "gitlab.com", "bitbucket.org", "linear.app", "figma.com", "notion.so", "notion.site",
        "docs.google.com", "drive.google.com", "mail.google.com", "calendar.google.com", "google.com",
        "slack.com", "app.slack.com", "discord.com", "youtube.com", "x.com", "twitter.com", "reddit.com",
        "localhost", "127.0.0.1", "medium.com", "substack.com",
    };

    private static readonly HashSet<string> GenericProjectWords = new(StringComparer.OrdinalIgnoreCase) {
        "home", "dashboard", "index", "main", "new", "untitled", "login", "signin", "sign", "auth",
        "settings", "preferences", "profile", "account", "search", "inbox", "feed", "explore",
        "notifications", "messages", "overview", "summary", "welcome", "start", "docs", "documentation",
        "pull", "pulls", "issue", "issues", "commit", "commits", "tree", "blob", "files", "edit",
        "view", "share", "watch", "app", "web", "site", "www", "api", "mail", "blog", "dev", "cloud",
        "com", "org", "net", "io", "ai", "co", "uk", "gov", "edu", "mil", "int",
        "example", "test", "invalid", "local", "localhost", "vercel", "netlify", "herokuapp", "pages",
        "cloudfront", "amazonaws", "azurewebsites", "appspot",
        "draft", "review", "daily", "weekly", "notes", "note", "guide", "page", "tab", "form",
    };

    private static readonly string[] LiveWorkTitleIndicators = [
        "unsubmitted", "unsaved", "draft", "compose", "checkout", "in call", "active call", "huddle",
        "live meeting", "video call", "voice call",
    ];

    private static readonly string[] LiveWorkHostPathIndicators = [
        "meet.google.com", "zoom.us/j/", "zoom.us/wc/", "teams.microsoft.com/l/meetup", "app.huddle",
        "/compose", "/checkout",
    ];

    #endregion

    #region Actions - Put Away Parsing

    private static PutAwayRequest? TryParsePutAway(string text) {
        if (PutAwayUnrelatedPattern().Match(text) is { Success: true } explicitMatch)
            return new(NormalizeProjectName(explicitMatch.Groups["project"].Value));
        if (PutAwayImplicitPattern().IsMatch(text)) return new(ExplicitProject: null);
        if (KeepOnlyPattern().Match(text) is { Success: true } keepMatch) {
            string project = keepMatch.Groups["project"].Value.Trim();
            if (CurrentProjectPhrases.Contains(project) || project.Length >= 2)
                return new(NormalizeProjectName(project));
        }
        return null;
    }

    private static string? NormalizeProjectName(string raw) {
        string cleaned = raw.Trim(' ', '"', '\'', '.', '?', '!');
        return CurrentProjectPhrases.Contains(cleaned) || cleaned.Length == 0 ? null : cleaned;
    }

    #endregion

    #region Actions - Put Away Resolution

    private static PaletteAnswer ResolvePutAway(PaletteContext context, PutAwayRequest request) {
        if (context.Space is not { } space) {
            return PrivateAnswer([new(PaletteSection.Card, [NoteRow("Current Space is locked",
                "Unlock this Space before organizing its tabs.")])]);
        }
        if (!context.Preferences.Offers(PaletteSource.OpenTabs)) {
            return PrivateAnswer([new(PaletteSection.Card, [NoteRow("Open Tabs are turned off in Command Bar settings",
                "Turn on Open Tabs in Settings → Command Bar to organize open tabs here.")])]);
        }
        var openTabs = space.Tabs.Where(tab => !tab.Placement.IsDurable && !tab.IsStartPage).ToList();
        if (openTabs.Count == 0) {
            return PrivateAnswer([new(PaletteSection.Card, [NoteRow("No open tabs to put away",
                "Pinned and saved tabs are always kept.")])]);
        }
        if (request.ExplicitProject is { } explicitName)
            return ResolveExplicitPutAway(context, space, openTabs, explicitName);
        return ResolveCurrentProjectPutAway(context, space, openTabs);
    }

    private static PaletteAnswer ResolveExplicitPutAway(PaletteContext context, SpaceState space,
        List<TabState> openTabs, string projectName) {
        var terms = Tokenize(projectName).Where(word => !StopWords.Contains(word)).ToList();
        if (terms.Count == 0) return AmbiguousProjectAnswer();
        var tree = space.Folders.Count > 0 ? new FolderTree(space.Folders) : null;
        var related = openTabs.Where(tab => TabMatchesTerms(tab, terms, tree)).ToList();
        if (related.Count == 0) {
            return PrivateAnswer([new(PaletteSection.Card, [NoteRow($"No open tabs match “{projectName}”",
                "Nothing was archived because Ode won’t put away all tabs on an unmatched project name.")])]);
        }
        var keptIds = related.Select(tab => tab.Id).ToHashSet();
        int liveProtectedCount = ProtectLiveTabs(context, space, openTabs, keptIds);
        IncludeSplitPartners(space, keptIds);
        var unrelated = openTabs.Where(tab => !keptIds.Contains(tab.Id)).ToList();
        return BuildPutAwayPreviewAnswer(projectName, keptIds.Count, liveProtectedCount, unrelated);
    }

    private static PaletteAnswer ResolveCurrentProjectPutAway(PaletteContext context, SpaceState space,
        List<TabState> openTabs) {
        var shown = space.Tabs.FirstOrDefault(tab => tab.Id == context.ShownTabId);
        if (shown is null || shown.IsStartPage) return AmbiguousProjectAnswer();
        var anchor = ExtractProjectAnchor(space, shown);
        if (anchor is null) return AmbiguousProjectAnswer();

        var keptIds = new HashSet<Guid>(anchor.ProtectedTabIds);
        foreach (var tab in openTabs)
            if (IsRelatedToAnchor(tab, anchor)) keptIds.Add(tab.Id);
        int liveProtectedCount = ProtectLiveTabs(context, space, openTabs, keptIds);
        IncludeSplitPartners(space, keptIds);
        var unrelated = openTabs.Where(tab => !keptIds.Contains(tab.Id)).ToList();
        return BuildPutAwayPreviewAnswer(anchor.Label, keptIds.Count, liveProtectedCount, unrelated);
    }

    /// Protects tabs with live work (drafts, active calls, media, PiP,
    /// agent-held, on-screen in another window, kept loaded, or explicit
    /// unsaved-draft/call title indicators) from being archived by cleanup.
    private static int ProtectLiveTabs(PaletteContext context, SpaceState space, List<TabState> openTabs,
        HashSet<Guid> keptIds) {
        var parents = openTabs.Select(tab => tab.ParentTabId).OfType<Guid>().ToHashSet();
        int added = 0;
        foreach (var tab in openTabs) {
            if (keptIds.Contains(tab.Id)) continue;
            bool isLiveProtected = tab.Id == context.ShownTabId || tab.SplitGroupId is not null
                || tab.ParentTabId is not null || parents.Contains(tab.Id)
                || context.ProtectedTabs.Contains(tab.Id)
                || context.PlayingTabs.Contains(tab.Id)
                || tab.KeepsPageLoaded
                || HasLiveWorkIndicators(tab);
            if (!isLiveProtected) continue;
            keptIds.Add(tab.Id);
            added++;
        }
        if (added > 0) IncludeSplitPartners(space, keptIds);
        return added;
    }

    private static bool HasLiveWorkIndicators(TabState tab) {
        string title = tab.DisplayTitle;
        foreach (var indicator in LiveWorkTitleIndicators)
            if (ContainsWordStart(title, indicator, wholeWord: false)) return true;
        string url = tab.Url ?? tab.SavedAddress ?? "";
        foreach (var indicator in LiveWorkHostPathIndicators)
            if (url.Contains(indicator, StringComparison.OrdinalIgnoreCase)) return true;
        return false;
    }

    private static ProjectAnchor? ExtractProjectAnchor(SpaceState space, TabState shown) {
        var place = PlaceText.Of(shown);
        HashSet<string> tokens = new(StringComparer.OrdinalIgnoreCase);
        HashSet<string> domains = new(StringComparer.OrdinalIgnoreCase);
        HashSet<Guid> protectedIds = [shown.Id];
        IncludeSplitPartners(space, protectedIds);
        IncludeNestedFamily(space, shown, protectedIds);

        string? label = CollectFolderAnchorTokens(space, shown, place, tokens);
        label = CollectPlaceAnchorTokens(place, domains, tokens, label);
        AddDistinctiveTokens(place.Core, tokens);
        if (tokens.Count == 0 && domains.Count == 0) return null;
        label ??= DistinctiveTokens(place.Core).FirstOrDefault()
            ?? (place.Name.Length > 0 ? place.Name : place.Host);
        return new(label, tokens, domains, protectedIds);
    }

    private static string? CollectFolderAnchorTokens(SpaceState space, TabState shown, PlaceText place, HashSet<string> tokens) {
        string? label = null;
        if (shown.FolderId is { } folderId && space.Folders.Count > 0) {
            string folderName = space.Folders.FirstOrDefault(folder => folder.Id == folderId)?.Title ?? "";
            if (folderName.Length > 0) {
                label = folderName;
                AddDistinctiveTokens(folderName, tokens);
            }
        }
        foreach (var folder in space.Folders) {
            var folderTokens = DistinctiveTokens(folder.Title);
            if (folderTokens.Count > 0 && folderTokens.Any(token => MatchesPlaceToken(place, token))) {
                label ??= folder.Title;
                foreach (var token in folderTokens) tokens.Add(token);
            }
        }
        return label;
    }

    private static bool MatchesPlaceToken(PlaceText place, string token) =>
        ContainsWordStart(place.Title, token, false)
            || place.HostLabels.FirstOrDefault() is { } firstHost && ContainsWordStart(firstHost, token, false)
            || place.PathSegments.Any(segment => ContainsWordStart(segment, token, false));

    private static string? CollectPlaceAnchorTokens(PlaceText place, HashSet<string> domains, HashSet<string> tokens, string? label) {
        if (place.Host.Length > 0 && !SharedPlatformHosts.Contains(place.Host)) {
            domains.Add(place.Host);
            // Only use the leftmost site-identifying host label when distinctive;
            // never add shared/parent suffix labels like "example" or "vercel".
            if (place.HostLabels.Count > 0) {
                string primaryLabel = place.HostLabels[0];
                if (primaryLabel.Length >= 3 && !GenericProjectWords.Contains(primaryLabel))
                    tokens.Add(primaryLabel);
            }
            return label;
        }
        if (place.PathSegments.Count > 0) {
            string firstSegment = place.PathSegments[0];
            if (firstSegment.Length >= 3 && !GenericProjectWords.Contains(firstSegment)) {
                tokens.Add(firstSegment);
                label ??= firstSegment;
            }
        }
        return label;
    }

    private static bool IsRelatedToAnchor(TabState tab, ProjectAnchor anchor) {
        if (anchor.ProtectedTabIds.Contains(tab.Id)) return true;
        var place = PlaceText.Of(tab);
        if (place.Host.Length > 0 && anchor.Domains.Contains(place.Host)) return true;
        var titleTokens = Tokenize(place.Title);
        if (titleTokens.Any(token => NonProjectCollisionWords.Contains(token))) return false;
        foreach (var token in anchor.Tokens) {
            if (ContainsWordStart(place.Title, token, wholeWord: token.Length <= 3)) return true;
            if (place.HostLabels.FirstOrDefault() is { } primaryLabel
                && ContainsWordStart(primaryLabel, token, wholeWord: token.Length <= 3)) return true;
            if (place.PathSegments.Any(segment => ContainsWordStart(segment, token, wholeWord: token.Length <= 3))) return true;
        }
        return false;
    }

    /// Always leads with a non-mutating `LocalNote` preview summary card so
    /// first-Return never silently archives tabs; the explicit `ArchiveSet`
    /// action row sits in `Actions`, followed by the inspectable `Preview` list.
    private static PaletteAnswer BuildPutAwayPreviewAnswer(string projectLabel,
        int keptCount, int liveProtectedCount, List<TabState> unrelated) {
        if (unrelated.Count == 0) {
            string extra = liveProtectedCount > 0 ? $" or protected ({liveProtectedCount} protected)" : "";
            return PrivateAnswer([new(PaletteSection.Card, [NoteRow("No unrelated open tabs to put away",
                $"All open tabs belong to {projectLabel}, are pinned/saved{extra}.")])]);
        }
        // Never archive a tab beyond the visible preview. A second pass can review the rest.
        int total = unrelated.Count;
        unrelated = unrelated.Take(PaletteSection.Preview.Limit).ToList();
        Guid[] unrelatedIds = [.. unrelated.Select(tab => tab.Id)];
        string actionTitle = $"Archive {unrelated.Count} unrelated {(unrelated.Count == 1 ? "tab" : "tabs")}";
        string subtitle = total > unrelated.Count
            ? $"Showing {unrelated.Count} of {total}. Only the listed tabs will move."
            : $"Keeps {keptCount} open, plus pinned and saved tabs. You can undo this.";
        var batch = new PaletteBatchAction(projectLabel, unrelatedIds, [], KeptCount: keptCount);
        var previewCard = NoteRow(
            "Put away unrelated tabs?", subtitle,
            "Save unfinished work before choosing Archive.");
        var actionRow = PaletteRow.Of(PaletteRowKind.ArchiveSet, actionTitle, subtitle, batchAction: batch, keepsDetail: true);
        var previewRows = unrelated.Select(tab => {
            var place = PlaceText.Of(tab);
            string host = place.Host.Length > 0 ? place.Host : (place.SpelledHost ?? "");
            return PaletteRow.Of(PaletteRowKind.Tab, tab.DisplayTitle, JoinParts("Would archive", host), tab: tab.Id,
                keepsDetail: true);
        }).ToList();
        return PrivateAnswer([
            new(PaletteSection.Card, [previewCard]),
            new(PaletteSection.Actions, [actionRow]),
            new(PaletteSection.Preview, previewRows),
        ]);
    }

    private static PaletteAnswer AmbiguousProjectAnswer() {
        return PrivateAnswer([new(PaletteSection.Card, [NoteRow("Choose a project to keep",
            "Open a project tab first, or type “put away everything unrelated to” followed by the project name.")])]);
    }

    private static bool TabMatchesTerms(TabState tab, IReadOnlyList<string> terms, FolderTree? tree) {
        var place = PlaceText.Of(tab);
        string? folderPath = tab.FolderId is { } folderId && tree is not null ? tree.PathTitle(folderId) : null;
        var synthetic = new LocalRecord(LocalRecordKind.OpenTab, place, tab.LastActivatedAt, tab.DisplayTitle,
            tab.Id, SubjectId: null, tab.Url, folderPath, IsShownTab: false);
        return terms.All(term => MatchTerm(term, synthetic) > 0);
    }

    private static void IncludeSplitPartners(SpaceState space, HashSet<Guid> keptIds) {
        var splitIds = space.Tabs.Where(tab => keptIds.Contains(tab.Id) && tab.SplitGroupId is not null)
            .Select(tab => tab.SplitGroupId!.Value).ToHashSet();
        if (splitIds.Count == 0) return;
        foreach (var tab in space.Tabs)
            if (tab.SplitGroupId is { } group && splitIds.Contains(group)) keptIds.Add(tab.Id);
    }

    private static void IncludeNestedFamily(SpaceState space, TabState shown, HashSet<Guid> keptIds) {
        Guid rootId = shown.ParentTabId ?? shown.Id;
        keptIds.Add(rootId);
        foreach (var tab in space.Tabs)
            if (tab.ParentTabId == rootId || tab.ParentTabId == shown.Id) keptIds.Add(tab.Id);
    }

    private static void AddDistinctiveTokens(string text, HashSet<string> target) {
        foreach (var token in DistinctiveTokens(text)) target.Add(token);
    }

    private static List<string> DistinctiveTokens(string text) =>
        [.. Tokenize(text).Where(word => word.Length >= 3 && !StopWords.Contains(word) && !GenericProjectWords.Contains(word))
            .Distinct(StringComparer.OrdinalIgnoreCase)];

    #endregion
}
