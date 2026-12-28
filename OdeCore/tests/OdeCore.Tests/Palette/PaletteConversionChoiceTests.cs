using OdeCore.Contracts;

using Xunit;

namespace OdeCore.Tests;

/// Incomplete conversion questions offer bounded, dimensionally honest local
/// answers without replacing search, a leading tab, or an entered scope.
public sealed partial class BrowserContractsTests {
    #region Actions - Conversion Choices

    [Fact]
    public void AnIncompleteOunceQuestionSeparatesWeightFromUSFluidVolumeAndEachRowOwnsItsCopyValue() {
        var (session, space) = PaletteSession([]);
        using var device = new TestDevice(session);
        var answer = device.Query(Asking(device.Open(space), "how many oz in a"));
        var rows = answer.Groups.Single(group => group.Section == PaletteSection.Card).Rows;

        Assert.Equal(PaletteRowKind.Search, answer.Groups[0].Rows[0].Kind);
        Assert.InRange(rows.Count, 2, 4);
        Assert.Contains(rows, row => row.Card is { Value: "16", Title: "16 ounces (weight)", Subtitle: "1 pound =" });
        Assert.Contains(rows, row => row.Card is { Value: "8", Title: "8 US fluid ounces", Subtitle: "1 US cup =" });
        Assert.Equal(rows.Count, rows.Distinct().Count());
        Assert.All(rows, row => {
            Assert.Equal(PaletteActivation.RunsCard, row.Kind.Activation);
            Assert.True(row.Card!.Kind.CopiesValue);
            Assert.NotNull(row.Card.Value);
            Assert.Null(row.Address);
        });
        Assert.Null(answer.DefinitionTerm);
        Assert.Null(answer.WebLookup);
    }

    [Theory]
    [InlineData("how many oz in a po", "1 pound =", "16")]
    [InlineData("how many oz in 2 po", "2 pounds =", "32")]
    [InlineData("how many oz in -2 po", "-2 pounds =", "-32")]
    [InlineData("how many cm in a ya", "1 yard =", "91.44")]
    [InlineData("how many cm in a me", "1 meter =", "100")]
    [InlineData("how many cm are in 2 me", "2 meters =", "200")]
    [InlineData("how many cm in 2,5 me", "2.5 meters =", "250")]
    [InlineData("how many fluid ounces in a US cu", "1 US cup =", "8")]
    [InlineData("HOW MANY CM IN A ME", "1 meter =", "100")]
    public void ConversionChoicesFilterUnitPrefixesAndKeepTheActualAmount(string text, string subtitle, string value) {
        var (session, space) = PaletteSession([]);
        using var device = new TestDevice(session);
        var answer = device.Query(Asking(device.Open(space), text));
        var row = Assert.Single(answer.Groups.Single(group => group.Section == PaletteSection.Card).Rows);

        Assert.Equal((subtitle, value), (row.Card!.Subtitle, row.Card.Value));
    }

    /// A last unit word in a question that another compatible unit's name
    /// starts with never answers for one of them alone: the list offers each,
    /// a whole name leads it, and a single letter after an article comes last.
    /// Letters at a request's end that name no unit whole list the units they
    /// start. Units within a thousandfold of the rest of the question come
    /// first, as spoons beside ounces and months beside days. A name no other
    /// unit extends still answers alone.
    [Theory]
    [InlineData("how many pounds in a ton", "2000 pounds", "2205 pounds")]
    [InlineData("10ft in mil", "3048 millimeters", "0.001894 miles")]
    [InlineData("how many ounces in a t", "0.1667 US fluid ounces", "32000 ounces (weight)")]
    [InlineData("how many days in a m", "30.42 days", "0.000694 days")]
    [InlineData("1 cup in t", "48 US teaspoons", "16 US tablespoons")]
    [InlineData("how many inches in a m", "0.03937 inches", "39.37 inches")]
    [InlineData("how many seconds in a m", "60 seconds", "2628000 seconds")]
    public void ALastUnitWordThatOtherUnitsExtendOffersEachOfThem(string text, string first, string also) {
        var (session, space) = PaletteSession([]);
        using var device = new TestDevice(session);
        var answer = device.Query(Asking(device.Open(space), text));
        var rows = answer.Groups.Single(group => group.Section == PaletteSection.Card).Rows;

        Assert.Equal(PaletteRowKind.Search, answer.Groups[0].Rows[0].Kind);
        Assert.InRange(rows.Count, 2, 4);
        Assert.Equal(first, rows[0].Card!.Title);
        Assert.Contains(rows, row => row.Card!.Title == also);
        Assert.All(rows, row => Assert.Equal(PaletteCardKind.Conversion, row.Card!.Kind));
    }

    /// A request that ends in a whole unit name, a symbol included, is
    /// complete, as is a question whose number is followed by one: it answers
    /// in that unit alone, though longer names start with it, so Tab copies
    /// the answer.
    [Theory]
    [InlineData("7 km to m", "7000 meters", "7 kilometers =")]
    [InlineData("10ft in m", "3.048 meters", "10 feet =")]
    [InlineData("5 km in mi", "3.107 miles", "5 kilometers =")]
    [InlineData("2 lb in g", "907.2 grams", "2 pounds =")]
    [InlineData("10 lb in ton", "0.005 US tons", "10 pounds =")]
    [InlineData("how many feet in 3 m", "9.843 feet", "3 meters =")]
    [InlineData("how many cm in 2 m", "200 centimeters", "2 meters =")]
    [InlineData("how many ml in 2 l", "2000 milliliters", "2 liters =")]
    public void ARequestEndingInAWholeUnitNameAnswersInThatUnitAlone(string text, string title, string subtitle) {
        var (session, space) = PaletteSession([]);
        using var device = new TestDevice(session);
        var answer = device.Query(Asking(device.Open(space), text));
        var row = Assert.Single(answer.Groups.Single(group => group.Section == PaletteSection.Card).Rows);

        Assert.Equal((title, subtitle), (row.Card!.Title, row.Card.Subtitle));
    }

    [Fact]
    public void LengthChoicesUseCompatibleCatalogUnitsAndBoundTheList() {
        var (session, space) = PaletteSession([]);
        using var device = new TestDevice(session);
        var rows = device.Query(Asking(device.Open(space), "how many cm in a")).Groups
            .Single(group => group.Section == PaletteSection.Card).Rows;

        Assert.InRange(rows.Count, 2, 4);
        Assert.Contains(rows, row => row.Card is { Value: "100", Title: "100 centimeters", Subtitle: "1 meter =" });
        Assert.Contains(rows, row => row.Card is { Value: "30.48", Title: "30.48 centimeters", Subtitle: "1 foot =" });
        Assert.All(rows, row => Assert.EndsWith("centimeters", row.Card!.Title));
    }

    [Theory]
    [InlineData("how many oz in a word")]
    [InlineData("how many ounces in a poundcake")]
    [InlineData("how many ounces in a pound cake")]
    [InlineData("how many oz in a cup of coffee")]
    [InlineData("how many cm in a kg")]
    [InlineData("how many cm in a cm")]
    [InlineData("cup of coffee")]
    [InlineData("ounces of gold price")]
    [InlineData("oz")]
    [InlineData("cm")]
    [InlineData("a")]
    [InlineData("how many o in a")]
    [InlineData("how many oz in apple")]
    [InlineData("https://example.org/how many oz in a")]
    [InlineData("example.org how many oz in a")]
    [InlineData("how many oz in a po/website")]
    [InlineData("how many oz in a imperial cup")]
    public void UnfinishedProseAndIncompatibleCompleteQuestionsDoNotBecomeConversionChoices(string text) {
        var (session, space) = PaletteSession([]);
        using var device = new TestDevice(session);
        var answer = device.Query(Asking(device.Open(space), text));
        Assert.DoesNotContain(answer.Groups, group => group.Section == PaletteSection.Card);
    }

    [Fact]
    public void ConversionChoicesRespectOptOutProvidersAndEveryEnteredScope() {
        var (session, space) = PaletteSession([]);
        using var device = new TestDevice(session);
        var window = device.Open(space);
        var question = Asking(window, "how many oz in a");
        var provider = device.Query(Asking(window, "yt")).OfferedSearch!.Provider;

        Assert.DoesNotContain(device.Query(question with { Provider = provider }).Groups, group => group.Section == PaletteSection.Card);
        foreach (var scope in PaletteScope.All)
            Assert.DoesNotContain(device.Query(question with { Scope = scope }).Groups.SelectMany(group => group.Rows),
                row => row.Card?.Kind == PaletteCardKind.Conversion);
        foreach (string entered in new[] { "$yt how many oz in a", "@tabs how many oz in a" })
            Assert.DoesNotContain(device.Query(question with { Text = entered }).Groups, group => group.Section == PaletteSection.Card);

        var preferences = device.Authority.Current.AppPreferences ?? AppPreferences.Default;
        device.Send(new SetAppPreferences(device.Workspace, preferences with {
            Palette = preferences.Palette with {
                Sources = [.. preferences.Palette.Sources.Select(choice => choice.Source == PaletteSource.Conversions
                    ? choice with { IsEnabled = false } : choice)]
            }
        }));
        Assert.DoesNotContain(device.Query(question).Groups, group => group.Section == PaletteSection.Card);
    }

    [Fact]
    public void ConversionChoicesStayLocalInPrivateWindowsAndCannotReplaceAStrongTabLead() {
        const string text = "how many oz in a";
        var (target, shown) = (Guid.NewGuid(), Guid.NewGuid());
        var (session, space) = PaletteSession([OpenTab(target, text, "https://notes.example.org/"),
            OpenTab(shown, "Elsewhere", "https://elsewhere.example.org/")]);
        using var device = new TestDevice(session, WorkspaceKind.Private);
        var window = device.Open(space, (space, shown));
        device.Send(new SetSearchSuggestions(true));
        var privateAnswer = device.Query(Asking(window, "how many cm in a"));
        Assert.InRange(privateAnswer.Groups.Single(group => group.Section == PaletteSection.Card).Rows.Count, 2, 4);
        Assert.Null(privateAnswer.SuggestionAddress);
        Assert.Null(privateAnswer.WebLookup);
        Assert.Null(privateAnswer.DefinitionTerm);

        var answer = device.Query(Asking(window, text));

        Assert.Equal(target, answer.Groups[0].Rows[0].TabId);
        Assert.Equal(PaletteRowKind.Search, answer.Groups.SelectMany(group => group.Rows).Single(row => row.Kind == PaletteRowKind.Search).Kind);
        Assert.InRange(answer.Groups.Single(group => group.Section == PaletteSection.Card).Rows.Count, 2, 4);
        Assert.Null(answer.SuggestionAddress);
        Assert.Null(answer.WebLookup);
        Assert.Null(answer.DefinitionTerm);
    }

    [Fact]
    public void ConversionChoicesRespectTheExistingInputLengthAndFiniteValueBounds() {
        var (session, space) = PaletteSession([]);
        using var device = new TestDevice(session);
        var window = device.Open(space);
        foreach (string text in new[] { "how many oz in a " + new string('p', 81), "how many cm in " + new string('9', 81) + " me",
            "how many cm in NaN me", "how many cm in Infinity me", "how many cm in 1e999 me" })
            Assert.DoesNotContain(device.Query(Asking(window, text)).Groups, group => group.Section == PaletteSection.Card);
    }
    #endregion
}
