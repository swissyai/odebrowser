using System.Buffers;
using System.Text.RegularExpressions;

namespace OdeCore.Domain;

/// A relative time window named at the end of a history query, such as
/// "github yesterday" or "docs from this week", with the subject query that
/// precedes it and the bounds in the device's local time zone.
internal sealed partial record HistoryTimeFilter(PaletteQuery Subject, DateTimeOffset Start, DateTimeOffset End, bool EndInclusive) {
    #region Static Variables

    private static readonly SearchValues<char> AddressChars = SearchValues.Create("./:\\");

    [GeneratedRegex(
        @"^(?<subject>.+?)\s+(?:from\s+)?(?<window>today|yesterday|this\s+week|past\s+week|last\s+week|(?:[1-9]|[12][0-9]|30|a|one|two|three|four|five|six|seven)\s+days?\s+ago)$",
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
        || text.EndsWith("week", StringComparison.OrdinalIgnoreCase)
        || text.EndsWith("ago", StringComparison.OrdinalIgnoreCase);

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
        if (DaysAgo(window) is { } days)
            return (LocalDayStart(localDate.AddDays(-days), zone), LocalDayStart(localDate.AddDays(-days + 1), zone), false);
        if (window.StartsWith("last", StringComparison.OrdinalIgnoreCase))
            return (LocalDayStart(localDate.AddDays(-14), zone), now, true);
        return (LocalDayStart(localDate.AddDays(-7), zone), now, true);
    }

    private static int? DaysAgo(string window) {
        if (!window.EndsWith("ago", StringComparison.OrdinalIgnoreCase)) return null;
        string first = window.Split(' ', StringSplitOptions.RemoveEmptyEntries)[0];
        if (int.TryParse(first, out int numeric) && numeric is >= 1 and <= 30) return numeric;
        return first.ToLowerInvariant() switch {
            "a" or "one" => 1,
            "two" => 2,
            "three" => 3,
            "four" => 4,
            "five" => 5,
            "six" => 6,
            "seven" => 7,
            _ => null,
        };
    }

    private static DateTimeOffset LocalDayStart(DateTime localDate, TimeZoneInfo zone) {
        var midnight = DateTime.SpecifyKind(localDate, DateTimeKind.Unspecified);
        if (zone.IsInvalidTime(midnight)) midnight = midnight.AddHours(1);
        return new DateTimeOffset(midnight, zone.GetUtcOffset(midnight));
    }

    #endregion
}
