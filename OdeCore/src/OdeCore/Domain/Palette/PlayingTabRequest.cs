namespace OdeCore.Domain;

/// What text asks for a tab that is playing audio right now, so the command
/// palette surfaces and leads with live audible tabs without hijacking ordinary
/// searches, addresses, or MediaFinder ("continue playing") phrases.
internal static class PlayingTabRequest {
    #region Static Variables

    private static readonly PaletteQuery EmptyQuery = new("");

    internal const int MatchScore = 1_300;

    private static readonly HashSet<string> Phrases = new(StringComparer.Ordinal) {
        "playing",
        "playing now",
        "now playing",
        "whats playing",
        "what is playing",
        "playing tab",
        "playing tabs",
        "tab playing",
        "tabs playing",
        "audible",
        "audible tab",
        "audible tabs",
        "noisy tab",
        "noisy tabs",
        "sound tab",
        "sound tabs",
        "audio tab",
        "audio tabs",
        "tab playing audio",
        "tabs playing audio",
        "tab playing sound",
        "tabs playing sound",
        "which tab is playing",
        "which tab is playing audio",
        "which tab is playing sound",
        "what tab is playing",
        "what tab is playing audio",
        "what tab is playing sound",
        "which tab is making noise",
        "what tab is making noise",
        "where is sound coming from",
        "where is the sound coming from",
        "wheres sound coming from",
        "wheres the sound coming from",
        "where is audio coming from",
        "where is the audio coming from",
        "wheres audio coming from",
        "wheres the audio coming from",
    };

    #endregion

    #region Actions

    /// Whether `text` plainly asks for tabs that are currently playing audio.
    public static bool Matches(string text) {
        if (string.IsNullOrWhiteSpace(text)) return false;
        if (text.AsSpan().IndexOfAny('.', '/', ':') >= 0) return false;
        if (MediaRequest.Of(text) is not null) return false;
        return Phrases.Contains(MediaRequest.Said(text));
    }

    /// Evidence that lets a live playing tab surface and lead for `text`.
    public static PaletteEvidence Evidence(PaletteContext context, PlaceText text, DateTimeOffset? lastUsed, bool isOpen, bool isKept,
        PaletteEvidence? existing) {
        var resolved = existing ?? context.Evidence(EmptyQuery, text, lastUsed, isOpen, isKept)!;
        return resolved with { Match = Math.Max(resolved.Match, MatchScore), LeadsByText = true };
    }

    /// Row detail naming a playing tab's audio state alongside `subtitle`.
    public static string Detail(string subtitle) =>
        string.IsNullOrEmpty(subtitle) ? "Playing audio" : $"Playing audio · {subtitle}";

    #endregion
}
