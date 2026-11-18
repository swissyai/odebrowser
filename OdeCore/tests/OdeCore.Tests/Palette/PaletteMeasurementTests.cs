using OdeCore.Contracts;

using Xunit;

namespace OdeCore.Tests;

/// Measurement words read by the device's measurement system setting: US
/// customary reads as it always has; UK reads cups and spoons as metric
/// kitchen measures, pints, quarts, gallons and fluid ounces as imperial and
/// a ton as the UK ton; metric reads cups and spoons as metric, a ton as the
/// tonne, and pints, quarts, gallons and fluid ounces as imperial. Explicit
/// names read as written. Every card names the system it used, and a word the
/// setting reads otherwise than US customary shows the US reading next. When
/// the setting's reading would set measures of two standards against each
/// other, as a US stick of butter in metric tablespoons or a metric cup in
/// imperial fluid ounces, and the US reading would not, the US reading leads
/// and the setting's comes next.
public sealed partial class BrowserContractsTests {
    #region Actions - Measurement systems

    [Theory]
    [InlineData("us", "1 cup in ml", "236.6 milliliters", "1 US cup =", null, null)]
    [InlineData("uk", "1 cup in ml", "250 milliliters", "1 metric cup =", "236.6 milliliters", "1 US cup =")]
    [InlineData("metric", "1 cup in ml", "250 milliliters", "1 metric cup =", "236.6 milliliters", "1 US cup =")]
    [InlineData("uk", "1 tbsp in ml", "15 milliliters", "1 metric tablespoon =", "14.79 milliliters", "1 US tablespoon =")]
    [InlineData("metric", "1 tsp in ml", "5 milliliters", "1 metric teaspoon =", "4.929 milliliters", "1 US teaspoon =")]
    [InlineData("uk", "1 pint in ml", "568.3 milliliters", "1 imperial pint =", "473.2 milliliters", "1 US pint =")]
    [InlineData("metric", "1 pint in ml", "568.3 milliliters", "1 imperial pint =", "473.2 milliliters", "1 US pint =")]
    [InlineData("uk", "1 quart in ml", "1137 milliliters", "1 imperial quart =", "946.4 milliliters", "1 US quart =")]
    [InlineData("metric", "1 gallon in liters", "4.546 liters", "1 imperial gallon =", "3.785 liters", "1 US gallon =")]
    [InlineData("uk", "1 fl oz in ml", "28.41 milliliters", "1 imperial fluid ounce =", "29.57 milliliters", "1 US fluid ounce =")]
    [InlineData("us", "1 ton in kg", "907.2 kilograms", "1 US ton =", null, null)]
    [InlineData("uk", "1 ton in kg", "1016 kilograms", "1 UK ton =", "907.2 kilograms", "1 US ton =")]
    [InlineData("metric", "1 ton in kg", "1000 kilograms", "1 tonne =", "907.2 kilograms", "1 US ton =")]
    [InlineData("uk", "how many pounds in a ton", "2240 pounds", "1 UK ton =", "2000 pounds", "1 US ton =")]
    [InlineData("metric", "how many pounds in a ton", "2205 pounds", "1 tonne =", "2000 pounds", "1 US ton =")]
    public void AWordTheSettingReadsNamesItsSystemAndOffersTheUSReadingNext(string system, string text, string title, string subtitle,
        string? otherTitle, string? otherSubtitle) {
        var rows = MeasuredRows(system, text);

        Assert.Equal((title, subtitle), (rows[0].Card!.Title, rows[0].Card!.Subtitle));
        if (otherTitle is null) Assert.Single(rows);
        else Assert.Equal((otherTitle, otherSubtitle), (rows[1].Card!.Title, rows[1].Card!.Subtitle));
        Assert.All(rows, row => Assert.True(row.Card!.Kind.CopiesValue));
    }

    [Theory]
    [InlineData("uk", "how many tablespoons in a stick of butter", "8 US tablespoons", "1 stick of butter =", "7.886 metric tablespoons")]
    [InlineData("metric", "how many tablespoons in a stick of butter", "8 US tablespoons", "1 stick of butter =", "7.886 metric tablespoons")]
    [InlineData("uk", "how many tablespoons in a US cup", "16 US tablespoons", "1 US cup =", "15.77 metric tablespoons")]
    [InlineData("uk", "how many ounces in a cup", "8 US fluid ounces", "1 US cup =", "8.799 imperial fluid ounces")]
    [InlineData("metric", "how many ounces in a cup", "8 US fluid ounces", "1 US cup =", "8.799 imperial fluid ounces")]
    [InlineData("uk", "how many cups in a gallon", "16 US cups", "1 US gallon =", "18.18 metric cups")]
    public void AReadingThatWouldMixStandardsLeadsWithTheUSReading(string system, string text, string title, string subtitle,
        string settingTitle) {
        var rows = MeasuredRows(system, text);

        Assert.Equal((title, subtitle), (rows[0].Card!.Title, rows[0].Card!.Subtitle));
        Assert.Equal(settingTitle, rows[1].Card!.Title);
        Assert.Equal(2, rows.Count);
    }

    [Theory]
    [InlineData("us", "1 imperial pint in ml", "568.3 milliliters", "1 imperial pint =")]
    [InlineData("us", "1 metric cup in ml", "250 milliliters", "1 metric cup =")]
    [InlineData("uk", "1 us pint in ml", "473.2 milliliters", "1 US pint =")]
    [InlineData("metric", "1 us cup in ml", "236.6 milliliters", "1 US cup =")]
    [InlineData("metric", "1 uk ton in kg", "1016 kilograms", "1 UK ton =")]
    [InlineData("uk", "5 km in miles", "3.107 miles", "5 kilometers =")]
    [InlineData("metric", "350 f to c", "176.7 degrees Celsius", "350 degrees Fahrenheit =")]
    [InlineData("uk", "how many ounces in a pound", "16 ounces", "1 pound =")]
    public void AnExplicitNameOrAWordNoSystemChangesReadsAsWritten(string system, string text, string title, string subtitle) {
        var row = Assert.Single(MeasuredRows(system, text));
        Assert.Equal((title, subtitle), (row.Card!.Title, row.Card!.Subtitle));
    }

    [Fact]
    public void ChoicesForAHalfTypedWordReadInTheSetting() {
        var rows = MeasuredRows("uk", "how many ml in a c");
        var butter = MeasuredRows("uk", "how many tablespoons in a st");

        Assert.Equal(("250 milliliters", "1 metric cup ="), (rows[0].Card!.Title, rows[0].Card!.Subtitle));
        Assert.Equal(("8 US tablespoons", "1 stick of butter ="), (butter[0].Card!.Title, butter[0].Card!.Subtitle));
    }

    [Fact]
    public void TheSettingIsTheDevicesAloneInMemoryAndUSCustomaryUntilNamed() {
        var (session, space) = PaletteSession([]);
        using var device = new TestDevice(session);
        var window = device.Open(space);
        Assert.Equal("236.6 milliliters", CardOf(device.Query(Asking(window, "1 cup in ml"))).Title);

        device.Send(new SetMeasurementSystem(MeasurementSystem.Metric));
        Assert.Equal("250 milliliters", MeasuredCards(device, window, "1 cup in ml")[0].Title);
        Assert.Equal("250 milliliters", MeasuredCards(device, device.Open(space), "1 cup in ml")[0].Title);

        using var reopened = new TestDevice(session.DeepClone());
        Assert.Equal("236.6 milliliters", CardOf(reopened.Query(Asking(reopened.Open(space), "1 cup in ml"))).Title);
        device.Send(new SetMeasurementSystem(MeasurementSystem.US));
        Assert.Equal("236.6 milliliters", CardOf(device.Query(Asking(window, "1 cup in ml"))).Title);
    }

    /// The card rows a palette under `system` shows for `text`, below its search.
    private static IReadOnlyList<PaletteRow> MeasuredRows(string system, string text) {
        var (session, space) = PaletteSession([]);
        using var device = new TestDevice(session);
        device.Send(new SetMeasurementSystem(MeasurementSystem.Named(system)!));
        var answer = device.Query(Asking(device.Open(space), text));
        Assert.Equal(PaletteRowKind.Search, answer.Groups[0].Rows[0].Kind);
        return answer.Groups.Single(group => group.Section == PaletteSection.Card).Rows;
    }

    private static IReadOnlyList<PaletteCard> MeasuredCards(TestDevice device, Guid window, string text) =>
        [.. device.Query(Asking(window, text)).Groups.Single(group => group.Section == PaletteSection.Card).Rows.Select(row => row.Card!)];

    #endregion
}
