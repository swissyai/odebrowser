using System.Text.RegularExpressions;

using OdeCore.Contracts;

namespace OdeCore.Domain;

internal static partial class LocalIntent {
    #region Types

    private sealed record OpenInSpaceRequest(string? TargetSpaceQuery, string? ExplicitSite, bool UsesCurrentSite);

    #endregion

    #region Static Variables

    [GeneratedRegex(
        @"^(?:open|reopen|load|view|switch|move)\s+(?:(?<current>(?:this|the\s+current|current)\s+(?:site|page|tab|url|link)|this|here)|(?<site>\S+\.\S+))\s+(?:with|in|using|under|to|as)\s+(?:my\s+|the\s+|a\s+)?(?<target>.+?)(?:\s+(?:identity|profile|space|account))?\s*[?.!]?$",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex OpenInSpaceForward();

    [GeneratedRegex(
        @"^(?:use|switch\s+to)\s+(?:my\s+|the\s+)?(?<target>.+?)\s+(?:identity|profile|space)\s+(?:for|on|with)\s+(?:this|the\s+current|current)\s+(?:site|page|tab|url)\s*[?.!]?$",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex OpenInSpaceReverse();

    private static readonly HashSet<string> GenericSpaceTargets = new(StringComparer.OrdinalIgnoreCase) {
        "another", "other", "different", "a different", "new", "identity", "profile", "space", "account",
    };

    #endregion

    #region Actions - Space Opening Parsing

    private static OpenInSpaceRequest? TryParseOpenInSpace(string text) {
        if (OpenInSpaceForward().Match(text) is { Success: true } forward) {
            string rawTarget = forward.Groups["target"].Value.Trim();
            bool hasIdentityWord = text.Contains("identity", StringComparison.OrdinalIgnoreCase)
                || text.Contains("profile", StringComparison.OrdinalIgnoreCase)
                || text.Contains("space", StringComparison.OrdinalIgnoreCase)
                || text.Contains("account", StringComparison.OrdinalIgnoreCase);
            bool usesCurrent = forward.Groups["current"].Success;
            if (!usesCurrent && !hasIdentityWord) return null;
            string? explicitSite = usesCurrent ? null : forward.Groups["site"].Value.Trim();
            return new(NormalizeSpaceTarget(rawTarget), explicitSite, usesCurrent);
        }
        if (OpenInSpaceReverse().Match(text) is { Success: true } reverse) {
            return new(NormalizeSpaceTarget(reverse.Groups["target"].Value.Trim()), ExplicitSite: null, UsesCurrentSite: true);
        }
        return null;
    }

    private static string? NormalizeSpaceTarget(string raw) {
        string cleaned = raw.Trim();
        foreach (var suffix in new[] { " identity", " profile", " space", " account" }) {
            if (cleaned.EndsWith(suffix, StringComparison.OrdinalIgnoreCase))
                cleaned = cleaned[..^suffix.Length].Trim();
        }
        return cleaned.Length == 0 || GenericSpaceTargets.Contains(cleaned) ? null : cleaned;
    }

    #endregion

    #region Actions - Space Opening Resolution

    private static PaletteAnswer ResolveOpenInSpace(PaletteContext context, OpenInSpaceRequest request) {
        if (context.IsPrivate) {
            return PrivateAnswer([new(PaletteSection.Card, [NoteRow("Private windows don’t switch Spaces",
                "Private browsing stays isolated from your persistent Spaces and profiles.")])]);
        }
        if (context.Space is not { } currentSpace) {
            return PrivateAnswer([new(PaletteSection.Card, [NoteRow("Current Space is locked",
                "Unlock this Space before opening its site in another Space.")])]);
        }
        if (!context.Preferences.Offers(PaletteSource.Spaces)) {
            return PrivateAnswer([new(PaletteSection.Card, [NoteRow("Spaces are turned off in Command Bar settings",
                "Turn on Spaces in Settings → Command Bar to open a site in another Space.")])]);
        }
        if (TargetAddress(context, currentSpace, request) is not { } target) {
            return PrivateAnswer([new(PaletteSection.Card, [NoteRow("No website open in this tab",
                "Open a webpage first, then choose a Space to open it in.")])]);
        }
        if (context.Spaces.Count == 0) {
            return PrivateAnswer([new(PaletteSection.Card, [NoteRow("No other Spaces in this workspace",
                $"Create another Space in Settings to open {target.Host} with a separate profile.")])]);
        }
        return BuildSpaceChoiceAnswer(context, currentSpace, target.Url, target.Host, request.TargetSpaceQuery);
    }

    /// Resolves and validates the target address. For current-tab site switches
    /// ("this site" / "this page"), strips path, query, fragment, and userinfo
    /// down to the validated `SiteOrigin` (`scheme://host[:port]/`) so private
    /// paths, tokens, or fragments never leak across Spaces.
    private static (string Url, string Host)? TargetAddress(PaletteContext context, SpaceState currentSpace,
        OpenInSpaceRequest request) {
        string? rawUrl;
        if (request.ExplicitSite is { } explicitSite) {
            rawUrl = ResolveExplicitWebAddress(explicitSite, context);
        } else {
            var shown = currentSpace.Tabs.FirstOrDefault(tab => tab.Id == context.ShownTabId);
            rawUrl = shown is null || shown.IsStartPage ? null : shown.Url ?? shown.SavedAddress;
        }
        if (rawUrl is null || !Uri.TryCreate(rawUrl, UriKind.Absolute, out var parsed)
            || WebScheme.Named(parsed.Scheme) is null || parsed.Host.Length == 0)
            return null;

        var origin = new SiteOrigin(parsed.Scheme, parsed.Host, parsed.IsDefaultPort ? -1 : parsed.Port);
        if (!origin.IsValid) return null;
        string host = PaletteMemory.WithoutWww(parsed.Host);
        string safeUrl = origin.DisplayName + "/";
        return (safeUrl, host);
    }

    private static string? ResolveExplicitWebAddress(string site, PaletteContext context) {
        try {
            var resolved = AddressResolution.Resolve(site, context.Search, allowsInternalPages: false);
            return resolved is { SearchQuery: null } ? resolved.Url : null;
        } catch (Rejected) {
            return null;
        }
    }

    /// Always requires an explicit Space choice (leading with a non-mutating
    /// summary card, never an automatic first-Return Space switch) and refuses
    /// direct `OpenInSpace` rows for locked or authentication-protected Spaces.
    private static PaletteAnswer BuildSpaceChoiceAnswer(PaletteContext context, SpaceState currentSpace,
        string url, string host, string? targetQuery) {
        if (targetQuery is null) {
            var allRows = context.Spaces.Select(other => SpaceActionRow(context, currentSpace, other, url, host)).ToList();
            return PrivateAnswer([
                new(PaletteSection.Card, [NoteRow($"Choose a Space for {host}",
                    $"Only {url} opens. The page path and query stay here.")]),
                new(PaletteSection.Spaces, allRows),
            ]);
        }

        var matching = MatchSpaces(context.Spaces, targetQuery);
        if (matching.Count == 1) {
            var chosen = matching[0];
            if (context.IsLocked(chosen)) {
                return PrivateAnswer([
                    new(PaletteSection.Card, [NoteRow($"{chosen.Settings.Name} is locked",
                        $"Unlock {chosen.Settings.Name} before opening {host} there. Locked Space data stays hidden.")]),
                    new(PaletteSection.Spaces, [SpaceActionRow(context, currentSpace, chosen, url, host)]),
                ]);
            }
            string profileNote = chosen.ProfileId != currentSpace.ProfileId
                ? "separate Space profile"
                : $"shares profile with {currentSpace.Settings.Name}";
            return PrivateAnswer([
                new(PaletteSection.Card, [NoteRow($"Open {host} in {chosen.Settings.Name}?",
                    $"Only {url} opens ({profileNote}). The page path and query stay here.")]),
                new(PaletteSection.Spaces, [SpaceActionRow(context, currentSpace, chosen, url, host)]),
            ]);
        }

        if (matching.Count > 1) {
            var rows = matching.Select(other => SpaceActionRow(context, currentSpace, other, url, host)).ToList();
            return PrivateAnswer([
                new(PaletteSection.Card, [NoteRow($"Multiple Spaces match “{targetQuery}”",
                    $"Choose where to open {url}. The page path and query stay here.")]),
                new(PaletteSection.Spaces, rows),
            ]);
        }

        var fallbackRows = context.Spaces.Select(other => SpaceActionRow(context, currentSpace, other, url, host)).ToList();
        bool namesCurrent = SpaceMatchesName(currentSpace.Settings.Name, targetQuery);
        string title = namesCurrent ? $"Already in {currentSpace.Settings.Name}" : $"No Space matching “{targetQuery}”";
        string subtitle = namesCurrent
            ? $"{host} is already open in {currentSpace.Settings.Name}. Choose another Space below if needed."
            : $"Choose an available Space below to open {url} (origin only), or create one in Settings.";
        return PrivateAnswer([
            new(PaletteSection.Card, [NoteRow(title, subtitle)]),
            new(PaletteSection.Spaces, fallbackRows),
        ]);
    }

    /// Returns every Space matching `targetQuery` (exact name, word-start, or
    /// palette query match) without hiding sibling matches such as "Work Ops"
    /// behind an exact match on "Work".
    private static List<SpaceState> MatchSpaces(IReadOnlyList<SpaceState> spaces, string targetQuery) {
        var parsed = new PaletteQuery(targetQuery);
        List<SpaceState> matches = [];
        foreach (var other in spaces) {
            string name = other.Settings.Name.Trim();
            if (string.Equals(name, targetQuery, StringComparison.OrdinalIgnoreCase)
                || ContainsWordStart(name, targetQuery, wholeWord: false)
                || parsed.Score(name) is not null
                || parsed.Abbreviates(name) is not null) {
                matches.Add(other);
            }
        }
        return matches;
    }

    private static bool SpaceMatchesName(string spaceName, string targetQuery) =>
        string.Equals(spaceName.Trim(), targetQuery, StringComparison.OrdinalIgnoreCase)
        || ContainsWordStart(spaceName, targetQuery, wholeWord: false)
        || new PaletteQuery(targetQuery).Score(spaceName) is not null;

    /// Never inspects `other.Tabs`, `other.History`, or `other.ArchivedTabs` —
    /// only its public name, symbol, profile separation, and lock/access state.
    private static PaletteRow SpaceActionRow(PaletteContext context, SpaceState currentSpace, SpaceState other,
        string url, string host) {
        if (context.IsLocked(other)) {
            return PaletteRow.Of(PaletteRowKind.Space, $"Unlock {other.Settings.Name}",
                $"Locked Space · Unlock before opening {host}", symbol: other.Settings.Symbol, subject: other.Id,
                keepsDetail: true);
        }
        bool separateProfile = other.ProfileId != currentSpace.ProfileId;
        string identityDetail = separateProfile
            ? $"Separate Space profile · {host}"
            : $"Shares profile with {currentSpace.Settings.Name} · {host}";
        return PaletteRow.Of(PaletteRowKind.OpenInSpace, other.Settings.Name,
            identityDetail, symbol: other.Settings.Symbol, subject: other.Id, address: url, keepsDetail: true);
    }

    #endregion
}
