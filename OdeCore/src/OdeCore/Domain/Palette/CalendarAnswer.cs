using System.Globalization;
using System.Text.RegularExpressions;

namespace OdeCore.Domain;

/// A question about dates a person typed and its answer, worked out from the
/// device's clock in its own time zone: how many days or weeks until a date,
/// how many days between two, which weekday a date falls on, when a holiday
/// is, the date some days from another, and how many days a month has. A
/// date is written with its month's name, as "December 25" or "25 Dec 2026",
/// in ISO form, as "2026-12-25", as today, tomorrow or yesterday, or as a
/// holiday; a month alone, as "december", is its first day only in "days
/// until december". A numeric date such as "03/04" reads differently by
/// region and is never guessed. Without a year, a date is its next one from
/// today.
internal sealed partial class CalendarAnswer {
    #region Types

    /// A holiday: the name the card gives it, the names people type for it,
    /// and the day it falls on in a year.
    private sealed record Holiday(string Name, string[] Names, Func<int, DateOnly> In);

    /// A date a person named, and the holiday it is, if any.
    private sealed record Named(DateOnly Date, string? Holiday);

    #endregion

    #region Static Variables

    /// The longest text read as a question about dates.
    private const int MaximumLength = 80;

    private static readonly Holiday[] Holidays = [
        new("Christmas", ["christmas", "christmas day", "xmas"], year => new(year, 12, 25)),
        new("Christmas Eve", ["christmas eve"], year => new(year, 12, 24)),
        new("New Year's Day", ["new year", "new years", "new year's", "new year's day", "new years day"], year => new(year, 1, 1)),
        new("New Year's Eve", ["new year's eve", "new years eve"], year => new(year, 12, 31)),
        new("Valentine's Day", ["valentine's day", "valentines day", "valentine's", "valentines"], year => new(year, 2, 14)),
        new("St Patrick's Day", ["st patrick's day", "st. patrick's day", "saint patrick's day", "st patricks day"], year => new(year, 3, 17)),
        new("Fourth of July", ["fourth of july", "4th of july"], year => new(year, 7, 4)),
        new("Halloween", ["halloween"], year => new(year, 10, 31)),
        // The fourth Thursday of November, the US holiday; the card says so.
        new("US Thanksgiving", ["thanksgiving", "thanksgiving day", "us thanksgiving"], Thanksgiving),
        // Western Easter, by the Gregorian computus.
        new("Easter Sunday", ["easter", "easter sunday"], Easter),
    ];

    #endregion

    #region Variables

    /// The answer as the card leads with it, such as "38 days".
    public string Title { get; }

    /// What the answer is about, such as "Until Christmas, Friday, December 25, 2026".
    public string Subtitle { get; }

    /// What Return copies, such as "38".
    public string Value { get; }

    #endregion

    #region Constructors

    private CalendarAnswer(string title, string subtitle, string value) {
        Title = title;
        Subtitle = subtitle;
        Value = value;
    }

    #endregion

    #region Actions - Reading

    /// What `typed` asks about dates on `now`'s day in `zone`, or null when it
    /// asks nothing this reads or names no date it reads.
    public static CalendarAnswer? Of(string typed, DateTimeOffset now, TimeZoneInfo zone) {
        ArgumentNullException.ThrowIfNull(typed);
        ArgumentNullException.ThrowIfNull(zone);
        string text = typed.Trim().ToLowerInvariant().Replace('’', '\'').TrimEnd('?').Trim();
        // Every question this reads names days or weeks, asks when or how long, or counts.
        if (text.Length is 0 or > MaximumLength || !Cue().IsMatch(text)) return null;
        var today = DateOnly.FromDateTime(TimeZoneInfo.ConvertTime(now, zone).DateTime);
        return Until(text, today) ?? Between(text, today) ?? Weekday(text, today) ?? When(text, today) ?? Offset(text, today)
            ?? MonthLength(text, today);
    }

    /// "how many days until christmas", "days till dec 25", "weeks until 2027-01-01".
    private static CalendarAnswer? Until(string text, DateOnly today) {
        var match = UntilDate().Match(text);
        if (!match.Success || Date(match.Groups["date"].Value, today, month: true) is not { } named) return null;
        int days = named.Date.DayNumber - today.DayNumber;
        string about = $"{named.Holiday}{(named.Holiday is null ? "" : ", ")}{Long(named.Date)}";
        if (match.Groups["unit"].Value == "weeks")
            return new($"{Number(days / 7.0)} weeks", $"{Count(days / 7, "week")} {Count(days % 7, "day")} until {about}", Number(days / 7.0));
        return days >= 0 ? new(Count(days, "day"), $"Until {about}", $"{days}") : new($"{Count(-days, "day")} ago", $"Since {about}", $"{days}");
    }

    /// "days between january 1 2026 and march 1 2026", "how many days from christmas to new year".
    /// A first date without a year takes the second's, or its next one; a second without one
    /// follows the first.
    private static CalendarAnswer? Between(string text, DateOnly today) {
        var match = BetweenDates().Match(text);
        if (!match.Success || Date(match.Groups["first"].Value, today, Year(match.Groups["second"].Value)) is not { } first
            || Date(match.Groups["second"].Value, today, first.Date.Year) is not { } second) return null;
        if (Year(match.Groups["second"].Value) is null && second.Date < first.Date
            && Date(match.Groups["second"].Value, today, first.Date.Year + 1) is { } following) second = following;
        int days = Math.Abs(second.Date.DayNumber - first.Date.DayNumber);
        string between = $"From {Long(first.Date)} to {Long(second.Date)}";
        return match.Groups["unit"].Value == "weeks"
            ? new($"{Number(days / 7.0)} weeks", between, Number(days / 7.0)) : new(Count(days, "day"), between, $"{days}");
    }

    /// "what day is christmas", "what day of the week was january 1 2000", "what day is it".
    private static CalendarAnswer? Weekday(string text, DateOnly today) {
        var match = WhatDay().Match(text);
        if (!match.Success || Date(match.Groups["date"].Value, today) is not { } named) return null;
        string day = named.Date.DayOfWeek.ToString();
        string? about = named.Holiday ?? (named.Date == today ? "Today" : null);
        return new(day, $"{about}{(about is null ? "" : ", ")}{Month(named.Date)} {named.Date.Day}, {named.Date.Year}", day);
    }

    /// "when is easter", "when is thanksgiving 2027": holidays only.
    private static CalendarAnswer? When(string text, DateOnly today) {
        var match = WhenIs().Match(text);
        if (!match.Success || Date(match.Groups["date"].Value, today) is not { Holiday: { } holiday } named) return null;
        int days = named.Date.DayNumber - today.DayNumber;
        string when = days == 0 ? "today" : days > 0 ? $"in {Count(days, "day")}" : $"{Count(-days, "day")} ago";
        return new(Long(named.Date), $"{holiday}, {when}", Long(named.Date));
    }

    /// "30 days from today", "2 weeks after christmas", "August 5 + 5", "december 25 - 10 days".
    private static CalendarAnswer? Offset(string text, DateOnly today) {
        var match = DaysFrom().Match(text);
        if (!match.Success) match = DatePlus().Match(text);
        if (!match.Success || Date(match.Groups["date"].Value, today) is not { } named
            || !int.TryParse(match.Groups["count"].Value, CultureInfo.InvariantCulture, out int count) || count > 100_000) return null;
        int days = count * (match.Groups["unit"].Value.StartsWith('w') ? 7 : 1);
        bool before = match.Groups["direction"].Value is "before" or "-";
        var date = named.Date.AddDays(before ? -days : days);
        string from = named.Holiday ?? (named.Date == today ? "today" : Long(named.Date));
        return new(Long(date), $"{Count(days, "day")} {(before ? "before" : "after")} {from}", Long(date));
    }

    /// "how many days in february", "days in february 2028".
    private static CalendarAnswer? MonthLength(string text, DateOnly today) {
        var match = DaysIn().Match(text);
        if (!match.Success || MonthOf(match.Groups["month"].Value) is not { } month) return null;
        int year = match.Groups["year"].Success ? int.Parse(match.Groups["year"].Value, CultureInfo.InvariantCulture) : today.Year;
        if (year is < 1 or > 9999) return null;
        int days = DateTime.DaysInMonth(year, month);
        return new(Count(days, "day"), $"{CultureInfo.InvariantCulture.DateTimeFormat.GetMonthName(month)} {year}", $"{days}");
    }

    #endregion

    #region Actions - Dates

    /// The date `text` names, its next one from `today` when it names no
    /// year, or in `year` when one is given for it; a month alone only when
    /// `month` allows it; null for anything else, a numeric date such as 03/04
    /// included.
    private static Named? Date(string text, DateOnly today, int? year = null, bool month = false) {
        string trimmed = text.Trim();
        if (trimmed.StartsWith("the ", StringComparison.Ordinal)) trimmed = trimmed[4..];
        if (Relative(trimmed, today) is { } relative) return new(relative, null);
        var match = HolidayYear().Match(trimmed);
        if (match.Success && Holidays.FirstOrDefault(holiday => holiday.Names.Contains(match.Groups["name"].Value)) is { } named) {
            int? given = match.Groups["year"].Success ? int.Parse(match.Groups["year"].Value, CultureInfo.InvariantCulture) : year;
            return Within(given, today, inYear => named.In(inYear)) is { } date ? new(date, named.Name) : null;
        }
        return Written(trimmed, today, year, month) is { } written ? new(written, null) : null;
    }

    private static DateOnly? Relative(string text, DateOnly today) => text switch {
        "today" or "now" or "it" => today,
        "tomorrow" => today.AddDays(1),
        "yesterday" => today.AddDays(-1),
        _ => null,
    };

    /// "december 25", "25 dec 2026", "dec. 25th", "december", "2026-12-25".
    private static DateOnly? Written(string text, DateOnly today, int? year, bool monthAlone) {
        if (Iso().Match(text) is { Success: true } iso)
            return Day(int.Parse(iso.Groups["year"].Value, CultureInfo.InvariantCulture),
                int.Parse(iso.Groups["month"].Value, CultureInfo.InvariantCulture), int.Parse(iso.Groups["day"].Value, CultureInfo.InvariantCulture));
        var match = MonthFirst().Match(text);
        if (!match.Success) match = DayFirst().Match(text);
        if (!match.Success || MonthOf(match.Groups["month"].Value) is not { } month || !monthAlone && !match.Groups["day"].Success)
            return null;
        int day = match.Groups["day"].Success ? int.Parse(match.Groups["day"].Value, CultureInfo.InvariantCulture) : 1;
        if (day is < 1 or > 31) return null;
        int? given = match.Groups["year"].Success ? int.Parse(match.Groups["year"].Value, CultureInfo.InvariantCulture) : year;
        return Within(given, today, inYear => Day(inYear, month, day));
    }

    /// The day `on` gives in `year`, or its next one from `today`; null when
    /// there is no such day, as February 29 in a common year.
    private static DateOnly? Within(int? year, DateOnly today, Func<int, DateOnly?> on) {
        if (year is { } given) return given is >= 1 and <= 9999 ? on(given) : null;
        return on(today.Year) is { } thisYear && thisYear >= today ? thisYear : today.Year < 9999 ? on(today.Year + 1) : null;
    }

    private static DateOnly? Day(int year, int month, int day) =>
        year is >= 1 and <= 9999 && month is >= 1 and <= 12 && day >= 1 && day <= DateTime.DaysInMonth(year, month)
            ? new DateOnly(year, month, day) : null;

    private static int? Year(string text) => YearIn().Match(text) is { Success: true } year
        ? int.Parse(year.Value, CultureInfo.InvariantCulture) : null;

    /// The month a name or its abbreviation of three letters or more names.
    private static int? MonthOf(string name) {
        string month = name.TrimEnd('.');
        if (month.Length < 3) return null;
        for (int index = 1; index <= 12; index++)
            if (CultureInfo.InvariantCulture.DateTimeFormat.GetMonthName(index).StartsWith(month, StringComparison.OrdinalIgnoreCase))
                return index;
        return null;
    }

    private static DateOnly Thanksgiving(int year) {
        var first = new DateOnly(year, 11, 1);
        return first.AddDays(((int)DayOfWeek.Thursday - (int)first.DayOfWeek + 7) % 7 + 21);
    }

    /// Western Easter Sunday in `year`, by the anonymous Gregorian algorithm.
    private static DateOnly Easter(int year) {
        int a = year % 19, b = year / 100, c = year % 100, d = b / 4, e = b % 4, f = (b + 8) / 25, g = (b - f + 1) / 3;
        int h = (19 * a + b - d - g + 15) % 30, i = c / 4, k = c % 4, l = (32 + 2 * e + 2 * i - h - k) % 7, m = (a + 11 * h + 22 * l) / 451;
        int month = (h + l - 7 * m + 114) / 31, day = (h + l - 7 * m + 114) % 31 + 1;
        return new DateOnly(year, month, day);
    }

    #endregion

    #region Actions - Writing

    /// `date` as the card writes it, such as "Friday, December 25, 2026".
    private static string Long(DateOnly date) => $"{date.DayOfWeek}, {Month(date)} {date.Day}, {date.Year}";

    private static string Month(DateOnly date) => CultureInfo.InvariantCulture.DateTimeFormat.GetMonthName(date.Month);

    private static string Count(int count, string unit) => $"{count} {unit}{(Math.Abs(count) == 1 ? "" : "s")}";

    private static string Number(double value) => value.ToString("0.###", CultureInfo.InvariantCulture);

    #endregion

    #region Grammar

    private const string MonthName = @"(?<month>jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sept?(?:ember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)\.?";

    [GeneratedRegex(@"^(?:how\s+many\s+)?(?<unit>days|weeks)\s+(?:are\s+(?:there\s+)?|is\s+it\s+|left\s+)?(?:until|till|til|'til|to|before)\s+(?<date>.+)$|^how\s+long\s+(?:is\s+it\s+)?(?:until|till|til|to)\s+(?<date>.+)$",
        RegexOptions.CultureInvariant)]
    private static partial Regex UntilDate();

    [GeneratedRegex(@"^(?:how\s+many\s+)?(?<unit>days|weeks)\s+(?:are\s+(?:there\s+)?)?(?:between|from)\s+(?<first>.+?)\s+(?:and|to|until|till)\s+(?<second>.+)$",
        RegexOptions.CultureInvariant)]
    private static partial Regex BetweenDates();

    [GeneratedRegex(@"^what\s+day\s+(?:of\s+the\s+week\s+)?(?:is|was|will\s+be|does|did)\s+(?<date>.+?)(?:\s+(?:fall|land)\s+on)?$",
        RegexOptions.CultureInvariant)]
    private static partial Regex WhatDay();

    [GeneratedRegex(@"^when\s+is\s+(?<date>.+)$", RegexOptions.CultureInvariant)]
    private static partial Regex WhenIs();

    [GeneratedRegex(@"^(?<count>\d{1,6})\s+(?<unit>days?|weeks?)\s+(?<direction>from|after|before)\s+(?<date>.+)$", RegexOptions.CultureInvariant)]
    private static partial Regex DaysFrom();

    [GeneratedRegex(@"^(?<date>.+?)\s*(?<direction>[+-])\s*(?<count>\d{1,6})(?:\s+(?<unit>days?|weeks?))?$", RegexOptions.CultureInvariant)]
    private static partial Regex DatePlus();

    [GeneratedRegex(@"^(?:how\s+many\s+)?days\s+(?:are\s+(?:there\s+)?)?in\s+" + MonthName + @"(?:\s+(?<year>\d{4}))?$", RegexOptions.CultureInvariant)]
    private static partial Regex DaysIn();

    [GeneratedRegex(@"^(?<name>[a-z.' ]+?)(?:\s+(?<year>\d{4}))?$", RegexOptions.CultureInvariant)]
    private static partial Regex HolidayYear();

    [GeneratedRegex(@"^(?<year>\d{4})-(?<month>\d{1,2})-(?<day>\d{1,2})$", RegexOptions.CultureInvariant)]
    private static partial Regex Iso();

    [GeneratedRegex(@"^" + MonthName + @"(?:\s+(?<day>\d{1,2})(?:st|nd|rd|th)?)?(?:,?\s+(?<year>\d{4}))?$", RegexOptions.CultureInvariant)]
    private static partial Regex MonthFirst();

    [GeneratedRegex(@"^(?<day>\d{1,2})(?:st|nd|rd|th)?\s+(?:of\s+)?" + MonthName + @"(?:,?\s+(?<year>\d{4}))?$", RegexOptions.CultureInvariant)]
    private static partial Regex DayFirst();

    [GeneratedRegex(@"\b\d{4}\b", RegexOptions.CultureInvariant)]
    private static partial Regex YearIn();

    [GeneratedRegex(@"day|week|\d|^when\s|^how\s+long\s", RegexOptions.CultureInvariant)]
    private static partial Regex Cue();

    #endregion
}
