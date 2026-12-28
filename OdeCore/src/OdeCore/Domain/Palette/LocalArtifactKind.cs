namespace OdeCore.Domain;

/// A kind of web page a person names conversationally when re-finding locally
/// (such as "paper", "documentation", "article", "video", or "repo"), matched
/// against real host, path, and title evidence rather than requiring the literal
/// word to appear in the page's title. Distinguishes primary artifacts (e.g. a
/// research paper or official documentation) from secondary discussion pages.
internal sealed class LocalArtifactKind {
    #region Static Variables

    private static readonly string[] DiscussionTitleHints = [
        "discussion", "comments", "commentary", "thread", "forum", "discussing", "reaction",
        "recap", "summary of", "notes on", "review of", "hacker news", "reddit",
    ];

    private static readonly string[] DiscussionHostHints = [
        "news.ycombinator.com", "reddit.com", "lobste.rs", "forum.", "discuss.", "community.",
    ];

    private static readonly string[] DiscussionPathHints = [
        "/comments/", "/discussion", "/discuss/", "/thread/", "/forum/", "/topic/",
    ];

    public static readonly LocalArtifactKind Paper = new(
        name: "paper",
        displayName: "paper",
        queryTerms: ["paper", "papers", "preprint", "preprints", "pdf", "study", "thesis", "dissertation", "research"],
        hostHints: ["arxiv.org", "openreview.net", "semanticscholar.org", "dl.acm.org", "ieeexplore.ieee.org", "biorxiv.org",
            "medrxiv.org", "ssrn.com", "nature.com", "science.org", "springer.com", "aclanthology.org", "proceedings.mlr.press",
            "proceedings.neurips.cc", "scholar.google", "pnas.org", "plos.org", "sciencedirect.com", "wiley.com", "jstor.org",
            "study.", "paper.", "papers.", "research.", "journal.", "preprint."],
        pathHints: [".pdf", "/pdf/", "/abs/", "/paper", "/papers/", "/preprint", "/doi/", "/pub/", "/publications/", "/study"],
        titleHints: ["paper", "preprint", "arxiv", "pdf", "study", "proceedings", "journal", "working paper", "research paper",
            "whitepaper", "thesis", "dissertation"],
        primaryTitleHints: ["research paper", "working paper", "whitepaper", "technical report", "preprint", "journal",
            "proceedings", "thesis", "dissertation", "pdf", "arxiv", "study"]);

    public static readonly LocalArtifactKind Documentation = new(
        name: "documentation",
        displayName: "documentation",
        queryTerms: ["documentation", "docs", "doc", "reference", "guide", "manual", "handbook", "spec", "specification", "api"],
        hostHints: ["docs.", "doc.", "developer.", "devdocs.io", "readthedocs.", "learn.microsoft.com", "pkg.go.dev",
            "developer.mozilla.org", "react.dev", "nodejs.org", "swift.org", "kotlinlang.org", "typescriptlang.org", "wiki."],
        pathHints: ["/docs/", "/doc/", "/documentation/", "/reference/", "/guide/", "/guides/", "/manual/", "/api/", "/handbook/",
            "/wiki/", "/learn/", "/tutorial/", "/spec/"],
        titleHints: ["documentation", "docs", "reference", "guide", "manual", "api", "handbook", "specification", "tutorial"],
        primaryTitleHints: ["documentation", "api documentation", "reference", "manual", "specification", "handbook"]);

    public static readonly LocalArtifactKind Article = new(
        name: "article",
        displayName: "article",
        queryTerms: ["article", "articles", "blog", "post", "essay", "newsletter", "writeup"],
        hostHints: ["substack.com", "medium.com", "dev.to", "hashnode.", "blog.", "news."],
        pathHints: ["/blog/", "/post/", "/posts/", "/article/", "/articles/", "/essay/", "/essays/", "/p/"],
        titleHints: ["blog", "article", "essay", "post", "newsletter"],
        primaryTitleHints: ["article", "essay", "blog", "writeup"]);

    public static readonly LocalArtifactKind Video = new(
        name: "video",
        displayName: "video",
        queryTerms: ["video", "videos", "talk", "lecture", "recording"],
        hostHints: ["youtube.com", "youtu.be", "vimeo.com", "loom.com", "twitch.tv"],
        pathHints: ["/watch", "/video", "/videos/", "/share/"],
        titleHints: ["video", "talk", "lecture", "keynote"],
        primaryTitleHints: ["video", "talk", "lecture", "keynote"]);

    public static readonly LocalArtifactKind Repository = new(
        name: "repository",
        displayName: "repository",
        queryTerms: ["repo", "repository", "codebase"],
        hostHints: ["github.com", "gitlab.com", "codeberg.org", "bitbucket.org"],
        pathHints: ["/tree/", "/blob/", "/pull/", "/issues/"],
        titleHints: ["github", "gitlab", "repository"],
        primaryTitleHints: ["repository", "github", "gitlab"]);

    public static IReadOnlyList<LocalArtifactKind> All { get; } = [Paper, Documentation, Article, Video, Repository];

    #endregion

    #region Variables

    public string Name { get; }
    public string DisplayName { get; }
    private readonly HashSet<string> queryTerms;
    private readonly string[] hostHints;
    private readonly string[] pathHints;
    private readonly string[] titleHints;
    private readonly string[] primaryTitleHints;

    #endregion

    #region Constructors

    private LocalArtifactKind(string name, string displayName, string[] queryTerms, string[] hostHints, string[] pathHints,
        string[] titleHints, string[] primaryTitleHints) {
        Name = name;
        DisplayName = displayName;
        this.queryTerms = new HashSet<string>(queryTerms, StringComparer.OrdinalIgnoreCase);
        this.hostHints = hostHints;
        this.pathHints = pathHints;
        this.titleHints = titleHints;
        this.primaryTitleHints = primaryTitleHints;
    }

    #endregion

    #region Actions - Matching

    /// Whether `word` names this artifact kind.
    public bool MatchesQueryTerm(string word) => queryTerms.Contains(word);

    /// Whether `prefix` starts a query term for any artifact kind,
    /// used to keep partial local refind prompts private while typing.
    public static bool MatchesAnyPrefix(string prefix) {
        if (prefix.Length == 0) return false;
        foreach (var kind in All)
            foreach (var term in kind.queryTerms)
                if (term.StartsWith(prefix, StringComparison.OrdinalIgnoreCase)) return true;
        return false;
    }

    /// The first artifact kind named by any word in `words`, or null.
    public static (LocalArtifactKind Kind, string Term)? FindIn(IReadOnlyList<string> words) {
        foreach (var word in words)
            foreach (var kind in All)
                if (kind.MatchesQueryTerm(word)) return (kind, word);
        return null;
    }

    /// Zero-allocation pre-filter over raw history title and URL before
    /// constructing `PlaceText`.
    public bool FastMatches(string title, string url) =>
        MatchesAny(url, hostHints) || MatchesAny(url, pathHints) || MatchesAny(title, titleHints);

    /// How strongly `place` evidences this artifact kind from its host, path,
    /// and title (0 when there is no real local evidence). Caps redundant
    /// stacking so an existing open tab on a documentation host isn't outranked
    /// by a history visit whose URL repeats the word "documentation".
    public int Score(PlaceText place) {
        int host = MatchesAny(place.Host, hostHints) ? 320 : 0;
        int path = MatchesAny(place.Address, pathHints) ? 280 : 0;
        int title = MatchesWord(place.Title, titleHints) ? 200 : 0;
        int strongest = Math.Max(host, Math.Max(path, title));
        if (strongest == 0) return 0;
        int secondary = (host > 0 ? 1 : 0) + (path > 0 ? 1 : 0) + (title > 0 ? 1 : 0) - 1;
        return strongest + secondary * 35;
    }

    /// Whether `place` carries strong primary-artifact evidence (such as a
    /// research paper title, PDF/academic host, or official documentation)
    /// rather than only a passing mention.
    public bool IsPrimary(PlaceText place) =>
        MatchesAny(place.Host, hostHints)
        || MatchesAny(place.Address, pathHints)
        || MatchesWord(place.Title, primaryTitleHints);

    /// Whether `place` appears to be a secondary discussion, forum thread, or
    /// commentary page rather than the primary artifact itself.
    public static bool IsSecondaryDiscussion(PlaceText place) =>
        MatchesWord(place.Title, DiscussionTitleHints)
        || MatchesAny(place.Host, DiscussionHostHints)
        || MatchesAny(place.Address, DiscussionPathHints);

    /// Whether any word in `words` explicitly asks for a discussion or thread.
    public static bool QueryAsksDiscussion(IReadOnlyList<string> words) {
        foreach (var word in words)
            if (word.Equals("discussion", StringComparison.OrdinalIgnoreCase)
                || word.Equals("comments", StringComparison.OrdinalIgnoreCase)
                || word.Equals("thread", StringComparison.OrdinalIgnoreCase)
                || word.Equals("forum", StringComparison.OrdinalIgnoreCase)
                || word.Equals("commentary", StringComparison.OrdinalIgnoreCase)
                || word.Equals("reaction", StringComparison.OrdinalIgnoreCase))
                return true;
        return false;
    }

    private static bool MatchesAny(string text, string[] hints) {
        if (text.Length == 0) return false;
        foreach (var hint in hints)
            if (text.Contains(hint, StringComparison.OrdinalIgnoreCase)) return true;
        return false;
    }

    private static bool MatchesWord(string title, string[] hints) {
        if (title.Length == 0) return false;
        foreach (var hint in hints) {
            int index = title.IndexOf(hint, StringComparison.OrdinalIgnoreCase);
            while (index >= 0) {
                bool startOk = index == 0 || !char.IsLetterOrDigit(title[index - 1]);
                int end = index + hint.Length;
                bool endOk = end == title.Length || !char.IsLetterOrDigit(title[end]);
                if (startOk && endOk) return true;
                index = title.IndexOf(hint, index + 1, StringComparison.OrdinalIgnoreCase);
            }
        }
        return false;
    }

    #endregion
}
