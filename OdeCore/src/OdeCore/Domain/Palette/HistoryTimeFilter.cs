using System.Buffers;
using System.Text.RegularExpressions;

namespace OdeCore.Domain;

/// A relative time window named at the end of a history query, such as
/// "github yesterday" or "docs from this week", with the subject query that
/// precedes it and the bounds in the device's local time zone.
internal sealed partial record HistoryTimeFilter(PaletteQuery Subject, DateTimeOffset Start, DateTimeOffset End, bool EndInclusive) {
    #region Static Variables

    private static readonly SearchValues<char> AddressChars = SearchValues.Create("./:\\");

    [GeneratedRegex(@"^(?<subject>.+?)\s+(?:from\s+)?(?<window>today|yesterday|this\s+week|past\s+week)$",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex Suffix();

    #endregion

    #region Actions - Filtering

    /// Whether `at` falls inside this window.
    public bool Contains(DateTimeOffset at) => at >= Start && (EndInclusive ? at <= End : at < End);

    /// The relative time filter named at the end of `text` in `zone` at `now`,
    /// or null when `text` names no such window or names only a time word or
    /// an address-like subject.
    public static HistoryTimeFilter? Of(string text, DateTimeOffset now, TimeZoneInfo zone) {
        ArgumentNullException.ThrowIfNull(text);
        ArgumentNullException.ThrowIfNull(zone);
        ReadOnlySpan<char> trimmed = text.AsSpan().Trim();
        if (trimmed.IsEmpty || !HasWhitespace(trimmed) || !EndsWithWindow(trimmed)) return null;
        if (Suffix().Match(trimmed.ToString()) is not { Success: true } match) return null;
        string subject = match.Groups["subject"].Value.Trim();
        if (subject.Length == 0 || string.Equals(subject, "from", StringComparison.OrdinalIgnoreCase)
            || HasAddressLikeWord(subject)) return null;
        var (start, end, endInclusive) = Window(match.Groups["window"].Value, now, zone);
        return new(new PaletteQuery(subject), start, end, endInclusive);
    }

    private static bool HasWhitespace(ReadOnlySpan<char> text) {
        foreach (char ch in text)
            if (char.IsWhiteSpace(ch)) return true;
        return false;
    }

    private static bool EndsWithWindow(ReadOnlySpan<char> text) =>
        text.EndsWith("today", StringComparison.OrdinalIgnoreCase)
        || text.EndsWith("yesterday", StringComparison.OrdinalIgnoreCase)
        || text.EndsWith("week", StringComparison.OrdinalIgnoreCase);

    private static bool HasAddressLikeWord(string subject) {
        foreach (string word in subject.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries))
            if (IsAddressLike(word)) return true;
        return false;
    }

    private static bool IsAddressLike(string word) {
        int end = word.Length;
        while (end > 0 && !char.IsLetterOrDigit(word[end - 1])) end--;
        return word.AsSpan(0, end).IndexOfAny(AddressChars) >= 0;
    }

    private static (DateTimeOffset Start, DateTimeOffset End, bool EndInclusive) Window(string window, DateTimeOffset now,
        TimeZoneInfo zone) {
        var localDate = TimeZoneInfo.ConvertTime(now, zone).Date;
        var todayStart = LocalDayStart(localDate, zone);
        if (window.Equals("today", StringComparison.OrdinalIgnoreCase)) return (todayStart, now, true);
        if (window.Equals("yesterday", StringComparison.OrdinalIgnoreCase))
            return (LocalDayStart(localDate.AddDays(-1), zone), todayStart, false);
        return (LocalDayStart(localDate.AddDays(-7), zone), now, true);
    }

    private static DateTimeOffset LocalDayStart(DateTime localDate, TimeZoneInfo zone) {
        var midnight = DateTime.SpecifyKind(localDate, DateTimeKind.Unspecified);
        if (zone.IsInvalidTime(midnight)) midnight = midnight.AddHours(1);
        return new DateTimeOffset(midnight, zone.GetUtcOffset(midnight));
    }

    #endregion
}
