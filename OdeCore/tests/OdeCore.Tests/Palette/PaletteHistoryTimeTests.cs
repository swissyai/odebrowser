using System.Text.Json.Nodes;

using OdeCore.Application;
using OdeCore.Contracts;
using OdeCore.Domain;

using Xunit;

namespace OdeCore.Tests;

/// Filtering Space history by a relative time window typed at the end of a
/// query ("github yesterday", "docs from today", "rfc this week"): evaluated
/// in the palette's local time zone, skipping bare time words and address-like
/// subjects, and keeping literal title matches without emitting duplicates.
public sealed partial class BrowserContractsTests {
    #region Actions - History time filtering

    [Theory]
    [InlineData("github today", "github", true)]
    [InlineData("github from today", "github", true)]
    [InlineData("github yesterday", "github", false)]
    [InlineData("github from yesterday", "github", false)]
    [InlineData("rfc this week", "rfc", true)]
    [InlineData("rfc from this week", "rfc", true)]
    [InlineData("rfc past week", "rfc", true)]
    [InlineData("rfc from past week", "rfc", true)]
    [InlineData("rfc last week", "rfc", true)]
    [InlineData("rfc from last week", "rfc", true)]
    [InlineData("github 2 days ago", "github", false)]
    [InlineData("github from 2 days ago", "github", false)]
    [InlineData("video two days ago", "video", false)]
    [InlineData("docs a day ago", "docs", false)]
    [InlineData("DOCS FROM YESTERDAY", "DOCS", false)]
    [InlineData("design docs from yesterday", "design docs", false)]
    [InlineData("mr. robot yesterday", "mr. robot", false)]
    [InlineData("  github   from   this  week  ", "github", true)]
    public void ARelativeTimeWindowParsesSupportedVariantsAndExtractsSubject(string typed, string subject, bool endInclusive) {
        var now = new DateTimeOffset(2026, 11, 18, 2, 30, 0, TimeSpan.Zero);
        var filter = Assert.IsType<HistoryTimeFilter>(HistoryTimeFilter.Of(typed, now, TimeZoneInfo.Utc));

        Assert.Equal(subject, filter.Subject.Text);
        Assert.Equal(endInclusive, filter.EndInclusive);
    }

    [Theory]
    [InlineData("")]
    [InlineData("   ")]
    [InlineData("github")]
    [InlineData("today")]
    [InlineData("yesterday")]
    [InlineData("this week")]
    [InlineData("past week")]
    [InlineData("from today")]
    [InlineData("from yesterday")]
    [InlineData("from this week")]
    [InlineData("from past week")]
    [InlineData("https://github.com yesterday")]
    [InlineData("github.com today")]
    [InlineData("localhost:3000 yesterday")]
    [InlineData("github.com/ode this week")]
    [InlineData("a/b today")]
    [InlineData(@"c:\docs today")]
    public void ARelativeTimeWindowRejectsBareTimeWordsAndAddressLikeSubjects(string typed) {
        var now = new DateTimeOffset(2026, 11, 18, 2, 30, 0, TimeSpan.Zero);

        Assert.Null(HistoryTimeFilter.Of(typed, now, TimeZoneInfo.Utc));
    }

    [Fact]
    public void ARelativeTimeWindowUsesLocalDayBoundariesInThePalettesTimeZone() {
        var zone = TimeZoneInfo.CreateCustomTimeZone("Test-5", TimeSpan.FromHours(-5), "Test-5", "Test-5");
        // 2026-11-18T02:30:00Z is 2026-11-17 21:30:00 in Test-5.
        var now = new DateTimeOffset(2026, 11, 18, 2, 30, 0, TimeSpan.Zero);
        var today = HistoryTimeFilter.Of("docs today", now, zone)!;
        var yesterday = HistoryTimeFilter.Of("docs yesterday", now, zone)!;
        var thisWeek = HistoryTimeFilter.Of("docs this week", now, zone)!;
        var pastWeek = HistoryTimeFilter.Of("docs past week", now, zone)!;

        var todayMidnight = new DateTimeOffset(2026, 11, 17, 5, 0, 0, TimeSpan.Zero);
        var yesterdayLastSecond = new DateTimeOffset(2026, 11, 17, 4, 59, 59, TimeSpan.Zero);
        var yesterdayMidnight = new DateTimeOffset(2026, 11, 16, 5, 0, 0, TimeSpan.Zero);
        var twoDaysAgoLastSecond = new DateTimeOffset(2026, 11, 16, 4, 59, 59, TimeSpan.Zero);
        var weekStart = new DateTimeOffset(2026, 11, 10, 5, 0, 0, TimeSpan.Zero);
        var beforeWeek = new DateTimeOffset(2026, 11, 10, 4, 59, 59, TimeSpan.Zero);
        var eightDaysAgo = new DateTimeOffset(2026, 11, 9, 12, 0, 0, TimeSpan.Zero);
        var future = now.AddMinutes(1);

        Assert.True(today.Contains(todayMidnight));
        Assert.False(yesterday.Contains(todayMidnight));

        Assert.True(yesterday.Contains(yesterdayLastSecond));
        Assert.False(today.Contains(yesterdayLastSecond));

        Assert.True(yesterday.Contains(yesterdayMidnight));
        Assert.False(yesterday.Contains(twoDaysAgoLastSecond));

        Assert.True(thisWeek.Contains(twoDaysAgoLastSecond));
        Assert.True(pastWeek.Contains(twoDaysAgoLastSecond));
        Assert.True(thisWeek.Contains(weekStart));
        Assert.True(pastWeek.Contains(weekStart));

        Assert.False(thisWeek.Contains(beforeWeek));
        Assert.False(pastWeek.Contains(beforeWeek));
        Assert.False(thisWeek.Contains(eightDaysAgo));
        Assert.False(pastWeek.Contains(eightDaysAgo));

        Assert.False(today.Contains(future));
        Assert.False(thisWeek.Contains(future));
        Assert.False(pastWeek.Contains(future));
    }

    [Fact]
    public void HistoryTimeFilteringReturnsOnlyInWindowMatchesInPaletteAndScopedHistory() {
        var zone = TimeZoneInfo.CreateCustomTimeZone("Test-5", TimeSpan.FromHours(-5), "Test-5", "Test-5");
        var now = new DateTimeOffset(2026, 11, 18, 2, 30, 0, TimeSpan.Zero);
        var todayEvening = new DateTimeOffset(2026, 11, 17, 20, 0, 0, TimeSpan.Zero);
        var yesterdayMidday = new DateTimeOffset(2026, 11, 16, 18, 0, 0, TimeSpan.Zero);
        var threeDaysAgo = new DateTimeOffset(2026, 11, 14, 18, 0, 0, TimeSpan.Zero);
        var eightDaysAgo = new DateTimeOffset(2026, 11, 9, 12, 0, 0, TimeSpan.Zero);
        var tenDaysAgo = new DateTimeOffset(2026, 11, 7, 18, 0, 0, TimeSpan.Zero);

        var (githubToday, githubYesterday, githubOld) = (Guid.NewGuid(), Guid.NewGuid(), Guid.NewGuid());
        var (docsToday, docsYesterday) = (Guid.NewGuid(), Guid.NewGuid());
        var (rfcThisWeek, rfcOld) = (Guid.NewGuid(), Guid.NewGuid());

        var space = HistorySpace(
            (githubToday, "https://github.example/issues/7", "Issue #7", todayEvening),
            (docsToday, "https://internal.example/docs/api", "API Docs", todayEvening),
            (githubYesterday, "https://github.example/pull/42", "Pull Request #42", yesterdayMidday),
            (docsYesterday, "https://internal.example/docs/intro", "Intro Docs", yesterdayMidday),
            (rfcThisWeek, "https://specs.example/rfc-9110", "RFC 9110 HTTP", threeDaysAgo),
            (rfcOld, "https://specs.example/rfc-2616", "RFC 2616 Old", eightDaysAgo),
            (githubOld, "https://github.example/commits/1", "Old Commit", tenDaysAgo));

        Assert.Equal([githubYesterday], HistoryIds(space, "github yesterday", now, zone));
        Assert.Equal([docsToday], HistoryIds(space, "docs today", now, zone));
        Assert.Equal([docsToday], HistoryIds(space, "docs from today", now, zone));
        Assert.Equal([rfcThisWeek], HistoryIds(space, "rfc this week", now, zone));
        Assert.Equal([rfcThisWeek], HistoryIds(space, "rfc past week", now, zone));
        Assert.Equal([githubYesterday], HistoryIds(space, "@history github yesterday", now, zone));
        Assert.Equal([githubYesterday], HistoryIds(space, "github yesterday", now, zone, PaletteScope.History));
        Assert.Equal([rfcThisWeek], HistoryIds(space, "rfc past week", now, zone, PaletteScope.History));
    }

    [Fact]
    public void LiteralTitleMatchingYesterdayStillMatchesAndNeverEmitsDuplicates() {
        var zone = TimeZoneInfo.Utc;
        var now = new DateTimeOffset(2026, 11, 18, 12, 0, 0, TimeSpan.Zero);
        var yesterday = now.AddDays(-1);
        var thirtyDaysAgo = now.AddDays(-30);

        var (beatlesOld, beatlesYesterday, beatlesWikiYesterday, beatlesWikiOld) =
            (Guid.NewGuid(), Guid.NewGuid(), Guid.NewGuid(), Guid.NewGuid());

        var space = HistorySpace(
            (beatlesYesterday, "https://music.example/beatles-yesterday", "Beatles - Yesterday", yesterday),
            (beatlesWikiYesterday, "https://wiki.example/beatles", "The Beatles", yesterday),
            (beatlesOld, "https://archive.example/beatles-yesterday", "Beatles - Yesterday", thirtyDaysAgo),
            (beatlesWikiOld, "https://old.example/beatles", "Beatles Anthology", thirtyDaysAgo));

        foreach (var scope in new PaletteScope?[] { null, PaletteScope.History }) {
            var ids = HistoryIds(space, "beatles yesterday", now, zone, scope);
            Assert.Equal(ids.Distinct().Count(), ids.Count);
            Assert.Equal(new HashSet<Guid> { beatlesYesterday, beatlesWikiYesterday, beatlesOld }, ids.ToHashSet());
            Assert.DoesNotContain(beatlesWikiOld, ids);
        }

        var singleSpace = HistorySpace((beatlesYesterday, "https://music.example/beatles-yesterday", "Beatles - Yesterday", yesterday));
        Assert.Equal([beatlesYesterday], HistoryIds(singleSpace, "beatles yesterday", now, zone));
        Assert.Equal([beatlesYesterday], HistoryIds(singleSpace, "beatles yesterday", now, zone, PaletteScope.History));
    }

    private static List<Guid> HistoryIds(SpaceState space, string text, DateTimeOffset now, TimeZoneInfo zone,
        PaletteScope? scope = null) {
        var palette = new Palette(space, shownTabId: null, isPrivate: false, allowsInternalPages: true, AppPreferences.Default,
            SearchCatalog.Starting(language: null, region: null), PaletteMemory.Starting(now.AddDays(1)), [], now, zone);
        var answer = palette.Answer(new PaletteSuggestions(Guid.NewGuid(), text, [], [], [], Provider: null, scope,
            AllowsCompletion: true, Pasteboard: null));
        return [.. answer.Groups.SelectMany(group => group.Rows)
            .Where(row => row.Kind == PaletteRowKind.History)
            .Select(row => row.SubjectId!.Value)];
    }

    private static SpaceState HistorySpace(params (Guid Id, string Url, string Title, DateTimeOffset VisitedAt)[] entries) {
        var history = entries.Select(entry => (JsonNode)new JsonObject {
            ["id"] = entry.Id.ToString("D"),
            ["url"] = entry.Url,
            ["title"] = entry.Title,
            ["firstVisitedAt"] = StoredSessionCodec.Seconds(entry.VisitedAt.AddHours(-1)),
            ["lastVisitedAt"] = StoredSessionCodec.Seconds(entry.VisitedAt),
            ["visitCount"] = 1
        });
        return StoredSessionCodec.DecodeSpace(new JsonObject {
            ["id"] = new JsonObject { ["rawValue"] = Guid.NewGuid().ToString("D") },
            ["profile"] = new JsonObject { ["id"] = Guid.NewGuid().ToString("D") },
            ["name"] = "Reading",
            ["tabs"] = new JsonArray(),
            ["history"] = new JsonArray([.. history])
        });
    }

    #endregion
}
