using System.Globalization;
using System.Text.RegularExpressions;

namespace OdeCore.Domain;

/// A natural-language time window extracted from a local Command Bar request
/// (such as "before lunch", "this morning", "yesterday afternoon", "last week",
/// "3 days ago", or "last Tuesday"), evaluated in the palette's local time zone,
/// with the remaining subject text and formatted local timestamp helper.
internal sealed partial record LocalTimeWindow(string Label, DateTimeOffset Start, DateTimeOffset End, bool EndInclusive,
    bool IsPartOfDay, string Remainder) {
    #region Static Variables

    [GeneratedRegex(
        @"(?:^|\s)(?:(?:from|around|during|in|on|at)\s+)?(?<phrase>yesterday\s+(?:before\s+lunch|after\s+lunch|morning|afternoon|evening)|before\s+lunch|before\s+noon|around\s+lunch|at\s+lunch|during\s+lunch|lunchtime|after\s+lunch|this\s+morning|in\s+the\s+morning|this\s+afternoon|in\s+the\s+afternoon|this\s+evening|in\s+the\s+evening|tonight|earlier\s+today|last\s+night|yesterday|today|this\s+week|past\s+week|last\s+week|past\s+few\s+days|(?:a\s+few|couple(?:\s+of)?)\s+days\s+ago|(?:[1-9]|[12][0-9]|30|a|one|two|three|four|five|six|seven)\s+days?\s+ago|last\s+(?:monday|tuesday|wednesday|thursday|friday|saturday|sunday)|last\s+month|past\s+month|earlier)(?:\s*$|[?.!,])",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex WindowPattern();

    #endregion

    #region Actions - Filtering

    /// Whether `at` falls inside this local time window.
    public bool Contains(DateTimeOffset at) => at >= Start && (EndInclusive ? at <= End : at < End);

    /// Extracts a natural-language time window from `text` in `zone` at `now`,
    /// or null when `text` names none.
    public static LocalTimeWindow? Extract(string text, DateTimeOffset now, TimeZoneInfo zone) {
        if (string.IsNullOrWhiteSpace(text)) return null;
        var match = WindowPattern().Match(text);
        if (!match.Success) return null;
        string phrase = NormalizeSpaces(match.Groups["phrase"].Value);
        string remainder = (text[..match.Index] + " " + text[(match.Index + match.Length)..]).Trim();
        var (start, end, inclusive, partOfDay, label) = Bounds(phrase, now, zone);
        return new(label, start, end, inclusive, partOfDay, remainder);
    }

    /// Formats `at` concisely in `zone` relative to `now` for row evidence,
    /// such as "Today, 11:20 AM", "Yesterday, 2:15 PM", or "Dec 10, 3:40 PM".
    public static string FormatEvidence(DateTimeOffset at, DateTimeOffset now, TimeZoneInfo zone) {
        var localNow = TimeZoneInfo.ConvertTime(now, zone);
        var localAt = TimeZoneInfo.ConvertTime(at, zone);
        string time = localAt.ToString("h:mm tt", CultureInfo.InvariantCulture);
        if (localAt.Date == localNow.Date) return $"Today, {time}";
        if (localAt.Date == localNow.Date.AddDays(-1)) return $"Yesterday, {time}";
        string day = localAt.ToString("MMM d", CultureInfo.InvariantCulture);
        return $"{day}, {time}";
    }

    /// Formats this window's date/time bounds concisely in `zone` relative to
    /// `now`, such as "Today, 12:00 AM–12:00 PM" or "Dec 7–Dec 13", so
    /// interpreted date constraints are always visible.
    public string FormatRange(DateTimeOffset now, TimeZoneInfo zone) {
        var localNow = TimeZoneInfo.ConvertTime(now, zone);
        var localStart = TimeZoneInfo.ConvertTime(Start, zone);
        var localEnd = TimeZoneInfo.ConvertTime(End, zone);
        if (IsPartOfDay) {
            string startTime = localStart.ToString("h:mm tt", CultureInfo.InvariantCulture);
            string endTime = localEnd.ToString("h:mm tt", CultureInfo.InvariantCulture);
            if (localStart.Date == localEnd.Date) {
                string dayLabel = DayLabel(localStart.Date, localNow.Date);
                return $"{dayLabel}, {startTime}–{endTime}";
            }
            return $"{DayLabel(localStart.Date, localNow.Date)} {startTime}–{DayLabel(localEnd.Date, localNow.Date)} {endTime}";
        }
        var endDate = EndInclusive ? localEnd.Date : localEnd.AddTicks(-1).Date;
        if (localStart.Date == endDate) return DayLabel(localStart.Date, localNow.Date);
        return $"{localStart.ToString("MMM d", CultureInfo.InvariantCulture)}–{endDate.ToString("MMM d", CultureInfo.InvariantCulture)}";
    }

    private static string DayLabel(DateTime date, DateTime today) =>
        date == today ? "Today"
            : date == today.AddDays(-1) ? "Yesterday"
            : date.ToString("MMM d", CultureInfo.InvariantCulture);

    private static (DateTimeOffset Start, DateTimeOffset End, bool Inclusive, bool PartOfDay, string Label) Bounds(
        string phrase, DateTimeOffset now, TimeZoneInfo zone) {
        var localDate = TimeZoneInfo.ConvertTime(now, zone).Date;
        string lowered = phrase.ToLowerInvariant();
        if (PartOfDayBounds(lowered, localDate, now, zone) is { } partOfDay) return partOfDay;
        if (RelativeBounds(lowered, localDate, now, zone) is { } relative) return relative;
        return (LocalDayStart(localDate, zone), now, true, false, lowered);
    }

    private static (DateTimeOffset Start, DateTimeOffset End, bool Inclusive, bool PartOfDay, string Label)? PartOfDayBounds(
        string lowered, DateTime localDate, DateTimeOffset now, TimeZoneInfo zone) {
        DateTimeOffset Cap(DateTimeOffset end) => end > now ? now : end;
        return lowered switch {
            "before lunch" => (LocalDayStart(localDate, zone), Cap(LocalTime(localDate, 12, 0, zone)), false, true, "before lunch"),
            "before noon" => (LocalDayStart(localDate, zone), Cap(LocalTime(localDate, 12, 0, zone)), false, true, "before noon"),
            "around lunch" or "at lunch" or "during lunch" or "lunchtime" =>
                (LocalTime(localDate, 11, 30, zone), Cap(LocalTime(localDate, 14, 0, zone)), true, true, "around lunch"),
            "after lunch" => (LocalTime(localDate, 12, 0, zone), Cap(LocalTime(localDate, 18, 0, zone)), true, true, "after lunch"),
            "this morning" or "in the morning" =>
                (LocalDayStart(localDate, zone), Cap(LocalTime(localDate, 12, 0, zone)), false, true, "this morning"),
            "this afternoon" or "in the afternoon" =>
                (LocalTime(localDate, 12, 0, zone), Cap(LocalTime(localDate, 18, 0, zone)), true, true, "this afternoon"),
            "this evening" or "in the evening" or "tonight" =>
                (LocalTime(localDate, 17, 0, zone), now, true, true, "this evening"),
            "earlier today" or "earlier" => (LocalDayStart(localDate, zone), now, true, true, "earlier today"),
            "last night" => (LocalTime(localDate.AddDays(-1), 18, 0, zone), Cap(LocalTime(localDate, 5, 0, zone)), false, true, "last night"),
            "yesterday morning" or "yesterday before lunch" =>
                (LocalDayStart(localDate.AddDays(-1), zone), LocalTime(localDate.AddDays(-1), 12, 0, zone), false, true, lowered),
            "yesterday afternoon" or "yesterday after lunch" =>
                (LocalTime(localDate.AddDays(-1), 12, 0, zone), LocalTime(localDate.AddDays(-1), 18, 0, zone), false, true, lowered),
            "yesterday evening" =>
                (LocalTime(localDate.AddDays(-1), 17, 0, zone), LocalDayStart(localDate, zone), false, true, "yesterday evening"),
            _ => null,
        };
    }

    private static (DateTimeOffset Start, DateTimeOffset End, bool Inclusive, bool PartOfDay, string Label)? RelativeBounds(
        string lowered, DateTime localDate, DateTimeOffset now, TimeZoneInfo zone) {
        if (lowered == "today") return (LocalDayStart(localDate, zone), now, true, false, "today");
        if (lowered == "yesterday") return (LocalDayStart(localDate.AddDays(-1), zone), LocalDayStart(localDate, zone), false, false, "yesterday");
        if (lowered == "last week") {
            int daysSinceMonday = ((int)localDate.DayOfWeek + 6) % 7;
            var thisWeekStart = localDate.AddDays(-daysSinceMonday);
            return (LocalDayStart(thisWeekStart.AddDays(-7), zone), LocalDayStart(thisWeekStart, zone), false, false, "last week");
        }
        if (lowered is "this week" or "past week")
            return (LocalDayStart(localDate.AddDays(-7), zone), now, true, false, lowered);
        if (lowered is "last month" or "past month")
            return (LocalDayStart(localDate.AddDays(-31), zone), now, true, false, lowered);
        if (lowered is "past few days" or "a few days ago" or "couple days ago" or "couple of days ago")
            return (LocalDayStart(localDate.AddDays(-5), zone), now, true, false, lowered);
        if (DaysAgo(lowered) is { } days)
            return (LocalDayStart(localDate.AddDays(-days), zone), LocalDayStart(localDate.AddDays(-days + 1), zone), false, false, lowered);
        if (LastWeekday(lowered) is { } weekday) {
            int offset = ((int)localDate.DayOfWeek - (int)weekday + 7) % 7;
            if (offset == 0) offset = 7;
            var day = localDate.AddDays(-offset);
            return (LocalDayStart(day, zone), LocalDayStart(day.AddDays(1), zone), false, false, lowered);
        }
        return null;
    }

    private static int? DaysAgo(string lowered) {
        if (!lowered.EndsWith("ago", StringComparison.Ordinal)) return null;
        string first = lowered.Split(' ', StringSplitOptions.RemoveEmptyEntries)[0];
        if (int.TryParse(first, out int numeric) && numeric is >= 1 and <= 30) return numeric;
        return first switch {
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

    private static DayOfWeek? LastWeekday(string lowered) {
        if (!lowered.StartsWith("last ", StringComparison.Ordinal)) return null;
        return lowered[5..] switch {
            "sunday" => DayOfWeek.Sunday,
            "monday" => DayOfWeek.Monday,
            "tuesday" => DayOfWeek.Tuesday,
            "wednesday" => DayOfWeek.Wednesday,
            "thursday" => DayOfWeek.Thursday,
            "friday" => DayOfWeek.Friday,
            "saturday" => DayOfWeek.Saturday,
            _ => null,
        };
    }

    private static DateTimeOffset LocalDayStart(DateTime localDate, TimeZoneInfo zone) => LocalTime(localDate, 0, 0, zone);

    private static DateTimeOffset LocalTime(DateTime localDate, int hour, int minute, TimeZoneInfo zone) {
        var wall = DateTime.SpecifyKind(localDate.AddHours(hour).AddMinutes(minute), DateTimeKind.Unspecified);
        if (zone.IsInvalidTime(wall)) wall = wall.AddHours(1);
        return new DateTimeOffset(wall, zone.GetUtcOffset(wall));
    }

    private static string NormalizeSpaces(string value) =>
        string.Join(' ', value.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries));

    #endregion
}
