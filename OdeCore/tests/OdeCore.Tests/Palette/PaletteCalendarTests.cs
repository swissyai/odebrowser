using OdeCore.Contracts;
using OdeCore.Domain;

using Xunit;

namespace OdeCore.Tests;

/// Questions about dates, answered from the palette's clock in its zone: days
/// and weeks until a date or holiday, days between two, the weekday a date
/// falls on, when a holiday is, a date some days from another, and the days
/// in a month. A numeric date that reads differently by region is never
/// guessed.
public sealed partial class BrowserContractsTests {
    #region Actions - Calendar

    private static readonly DateTimeOffset CalendarNow = new(2026, 11, 17, 12, 0, 0, TimeSpan.Zero);

    [Theory]
    [InlineData("how many days until christmas", "38 days", "Until Christmas, Friday, December 25, 2026", "38")]
    [InlineData("days till dec 25", "38 days", "Until Friday, December 25, 2026", "38")]
    [InlineData("how many days to christmas?", "38 days", "Until Christmas, Friday, December 25, 2026", "38")]
    [InlineData("how many weeks until christmas", "5.429 weeks", "5 weeks 3 days until Christmas, Friday, December 25, 2026", "5.429")]
    [InlineData("days until thanksgiving", "9 days", "Until US Thanksgiving, Thursday, November 26, 2026", "9")]
    [InlineData("days until easter", "131 days", "Until Easter Sunday, Sunday, March 28, 2027", "131")]
    [InlineData("days until december", "14 days", "Until Tuesday, December 1, 2026", "14")]
    [InlineData("days until january 1 2020", "2512 days ago", "Since Wednesday, January 1, 2020", "-2512")]
    [InlineData("days between january 1 2026 and march 1 2026", "59 days", "From Thursday, January 1, 2026 to Sunday, March 1, 2026", "59")]
    [InlineData("how many days from christmas to new year", "7 days", "From Friday, December 25, 2026 to Friday, January 1, 2027", "7")]
    [InlineData("what day is christmas", "Friday", "Christmas, December 25, 2026", "Friday")]
    [InlineData("what day of the week was january 1 2000", "Saturday", "January 1, 2000", "Saturday")]
    [InlineData("what day is it", "Tuesday", "Today, November 17, 2026", "Tuesday")]
    [InlineData("when is easter", "Sunday, March 28, 2027", "Easter Sunday, in 131 days", "Sunday, March 28, 2027")]
    [InlineData("30 days from today", "Thursday, December 17, 2026", "30 days after today", "Thursday, December 17, 2026")]
    [InlineData("august 5 + 5", "Tuesday, August 10, 2027", "5 days after Thursday, August 5, 2027", "Tuesday, August 10, 2027")]
    [InlineData("2 weeks before christmas", "Friday, December 11, 2026", "14 days before Christmas", "Friday, December 11, 2026")]
    [InlineData("how many days in february 2028", "29 days", "February 2028", "29")]
    public void ADateQuestionIsAnsweredFromThePalettesClock(string typed, string title, string subtitle, string value) {
        var answer = Assert.IsType<CalendarAnswer>(CalendarAnswer.Of(typed, CalendarNow, TimeZoneInfo.Utc));
        Assert.Equal((title, subtitle, value), (answer.Title, answer.Subtitle, answer.Value));
    }

    [Theory]
    [InlineData("days until 03/04")]
    [InlineData("what day is 3/4/2027")]
    [InlineData("days until 12/25")]
    [InlineData("days until february 30")]
    [InlineData("christmas movies")]
    [InlineData("easter eggs")]
    [InlineData("what day is good for a picnic")]
    [InlineData("days of our lives")]
    [InlineData("100 days of code")]
    [InlineData("when is the next full moon")]
    [InlineData("what day is july")]
    [InlineData("days between january 1 2026 and mar")]
    public void TextThatNamesNoDateItReadsHasNoDateAnswer(string typed) =>
        Assert.Null(CalendarAnswer.Of(typed, CalendarNow, TimeZoneInfo.Utc));

    [Fact]
    public void ADateAnswerShowsBelowTheSearchAndTurnsOffWithConversions() {
        var (session, space) = PaletteSession([]);
        using var device = new TestDevice(session);
        device.Clock.Now = CalendarNow;
        var window = device.Open(space);
        var answer = device.Query(Asking(window, "days until christmas"));

        Assert.Equal(PaletteRowKind.Search, answer.Groups[0].Rows[0].Kind);
        var card = CardOf(answer);
        Assert.True(card.Kind.CopiesValue);
        Assert.Equal("38", card.Value);
        Assert.Null(answer.WebLookup);

        var preferences = device.Authority.Current.AppPreferences ?? AppPreferences.Default;
        device.Send(new SetAppPreferences(device.Workspace, preferences with {
            Palette = preferences.Palette with {
                Sources = [.. preferences.Palette.Sources.Select(choice => choice.Source == PaletteSource.Conversions
                    ? choice with { IsEnabled = false } : choice)]
            }
        }));
        Assert.DoesNotContain(device.Query(Asking(window, "days until christmas")).Groups, group => group.Section == PaletteSection.Card);
    }

    #endregion
}
