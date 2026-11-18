using OdeCore.Contracts;
using OdeCore.Domain;

using Xunit;

namespace OdeCore.Tests;

/// The one short answer the palette shows below the search, worked out on
/// the device: unit conversions, the time somewhere, and a definition the
/// platform looked up in the Mac's dictionary. The search still leads, the
/// card copies or looks up, and each kind turns off on its own.
public sealed partial class BrowserContractsTests {
    [Theory]
    [InlineData("27 * 14", "378")]
    [InlineData("  20 % Of 80  ", "16")]
    [InlineData("20% off 80", "64")]
    [InlineData("what is 20% of 80", "16", "20% of 80")]
    [InlineData("what's 15 percent of 200?", "30", "15 percent of 200")]
    [InlineData("1,000 * 3", "3000")]
    [InlineData("square root of 81", "9")]
    [InlineData("sqrt(144)", "12")]
    [InlineData("cube root of 27", "3")]
    [InlineData("5 squared", "25")]
    [InlineData("7 times 8", "56")]
    [InlineData("2 power 10", "1024")]
    [InlineData("2 to the power of 8", "256")]
    public void ArithmeticKeepsSearchAsReturnAndOffersOneLocalCopyAction(string typed, string value, string? expression = null) {
        var (session, space) = PaletteSession([]);
        using var device = new TestDevice(session);
        var window = device.Open(space);
        device.Send(new SetSearchSuggestions(true));
        var preferences = device.Authority.Current.AppPreferences ?? AppPreferences.Default;
        device.Send(new SetAppPreferences(device.Workspace, preferences with {
            Palette = preferences.Palette with {
                Sources = [.. preferences.Palette.Sources.Select(choice =>
                    choice.Source == PaletteSource.WebAnswers ? choice with { IsEnabled = true } : choice)]
            }
        }));

        var answer = device.Query(Asking(window, typed));

        Assert.Equal(PaletteRowKind.Search, answer.Groups[0].Rows[0].Kind);
        var card = CardOf(answer);
        Assert.Equal((value, $"{expression ?? typed.Trim()} =", value), (card.Title, card.Subtitle, card.Value));
        Assert.True(card.Kind.CopiesValue);
        Assert.Null(answer.SuggestionAddress);
        Assert.Null(answer.WebLookup);
        Assert.Null(answer.DefinitionTerm);
        Assert.Single(answer.Groups.SelectMany(group => group.Rows), row => row.Card is not null);
        Assert.DoesNotContain(answer.Groups.SelectMany(group => group.Rows), row => row.Kind == PaletteRowKind.Calculation);

        preferences = device.Authority.Current.AppPreferences ?? AppPreferences.Default;
        device.Send(new SetAppPreferences(device.Workspace, preferences with {
            Palette = preferences.Palette with {
                Sources = [.. preferences.Palette.Sources.Select(choice =>
                    choice.Source == PaletteSource.Calculator ? choice with { IsEnabled = false } : choice)]
            }
        }));
        Assert.DoesNotContain(device.Query(Asking(window, typed)).Groups, group => group.Section == PaletteSection.Card);
    }

    /// Percentages read as Apple's and Google's calculators read them: a
    /// percentage added to an amount is a share of that amount, a tip shows
    /// its total and copies the tip, and a share asked for is a percentage.
    [Theory]
    [InlineData("80 + 15%", "92", "92")]
    [InlineData("80 - 15%", "68", "68")]
    [InlineData("15% tip on 80", "12 tip, 92 total", "12")]
    [InlineData("15% tip on $80", "$12 tip, $92 total", "12")]
    [InlineData("what percent is 20 of 80", "25%", "25%")]
    [InlineData("20 is what percent of 80", "25%", "25%")]
    [InlineData("1/8 is what %", "12.5%", "12.5%")]
    [InlineData("0.25 is what percent", "25%", "25%")]
    [InlineData("50 is 20% of what", "250", "250")]
    [InlineData("percentage change from 80 to 100", "25%", "25%")]
    [InlineData("percent change from 100 to 80", "-20%", "-20%")]
    [InlineData("percent decrease from 100 to 80", "20%", "20%")]
    [InlineData("15% decrease from 813", "691.05", "691.05")]
    [InlineData("750 m as % of 3 km", "25%", "25%")]
    [InlineData("1.75 as fraction", "7/4 = 1 3/4", "7/4")]
    [InlineData("0.125 as a fraction", "1/8", "1/8")]
    public void PercentagesReadTheWayCalculatorsReadThem(string typed, string title, string value) {
        var (session, space) = PaletteSession([]);
        using var device = new TestDevice(session);
        var answer = device.Query(Asking(device.Open(space), typed));

        Assert.Equal(PaletteRowKind.Search, answer.Groups[0].Rows[0].Kind);
        var card = CardOf(answer);
        Assert.Equal((PaletteCardKind.Calculation, title, $"{typed} =", value), (card.Kind, card.Title, card.Subtitle, card.Value));
    }

    [Theory]
    [InlineData("5 km in miles", "3.107 miles", "5 kilometers =", "3.107")]
    [InlineData("72 f to c", "22.22 degrees Celsius", "72 degrees Fahrenheit =", "22.22")]
    [InlineData("convert 2 cups to ml", "473.2 milliliters", "2 US cups =", "473.2")]
    [InlineData("how many ounces in a pound", "16 ounces", "1 pound =", "16")]
    [InlineData("how many ounces in pound", "16 ounces", "1 pound =", "16")]
    [InlineData("how many ounces in 2pounds", "32 ounces", "2 pounds =", "32")]
    [InlineData("16 oz in pounds", "1 pound", "16 ounces =", "1")]
    [InlineData("ounces to pounds", "0.0625 pounds", "1 ounce =", "0.0625")]
    [InlineData("grams to kilograms", "0.001 kilograms", "1 gram =", "0.001")]
    [InlineData("tsp to ml", "4.929 milliliters", "1 US teaspoon =", "4.929")]
    [InlineData("how many oz in a pound?", "16 ounces", "1 pound =", "16")]
    [InlineData("how many fluid ounces in a US cup", "8 US fluid ounces", "1 US cup =", "8")]
    [InlineData("how many fluid ounces in a cup", "8 US fluid ounces", "1 US cup =", "8")]
    // Beside a volume an ounce is the US fluid ounce, either way round; beside a weight it stays a weight.
    [InlineData("how many ounces in a cup", "8 US fluid ounces", "1 US cup =", "8")]
    [InlineData("1 cup in oz", "8 US fluid ounces", "1 US cup =", "8")]
    [InlineData("how many oz in a gallon", "128 US fluid ounces", "1 US gallon =", "128")]
    [InlineData("8 oz to cups", "1 US cup", "8 US fluid ounces =", "1")]
    [InlineData("500 ml to oz", "16.91 US fluid ounces", "500 milliliters =", "16.91")]
    [InlineData("100 grams to oz", "3.527 ounces", "100 grams =", "3.527")]
    // Without "how many", an article, an amount or "per" still asks how many of the first unit.
    [InlineData("tbsp in a cup", "16 US tablespoons", "1 US cup =", "16")]
    [InlineData("ounces in a pound", "16 ounces", "1 pound =", "16")]
    [InlineData("feet in a mile", "5280 feet", "1 mile =", "5280")]
    [InlineData("tablespoons per cup", "16 US tablespoons", "1 US cup =", "16")]
    [InlineData("how many ounces to a pound", "16 ounces", "1 pound =", "16")]
    [InlineData("how many teaspoons make a tablespoon", "3 US teaspoons", "1 US tablespoon =", "3")]
    [InlineData("how many cups is 16 oz", "2 US cups", "16 US fluid ounces =", "2")]
    [InlineData("how many mph is 100 km/h", "62.14 miles per hour", "100 kilometers per hour =", "62.14")]
    [InlineData("what is 350 f in celsius", "176.7 degrees Celsius", "350 degrees Fahrenheit =", "176.7")]
    [InlineData("1/2 cup in tbsp", "8 US tablespoons", "0.5 US cups =", "8")]
    [InlineData("how many tablespoons in 1/4 cup", "4 US tablespoons", "0.25 US cups =", "4")]
    [InlineData("3/4 cup to oz", "6 US fluid ounces", "0.75 US cups =", "6")]
    [InlineData("how many ounces in a half gallon", "64 US fluid ounces", "0.5 US gallons =", "64")]
    // A ton is the US short ton and the card says so; the tonne and the long ton stay distinct.
    [InlineData("2 tons to kg", "1814 kilograms", "2 US tons =", "1814")]
    [InlineData("how many pounds in a long ton", "2240 pounds", "1 long ton =", "2240")]
    [InlineData("1 tonne in pounds", "2205 pounds", "1 tonne =", "2205")]
    [InlineData("1 US legal cup in milliliters", "240 milliliters", "1 US legal cup =", "240")]
    // A US stick of butter names its ingredient, so it converts by volume and by weight.
    [InlineData("how many tablespoons in a stick of butter", "8 US tablespoons", "1 stick of butter =", "8")]
    [InlineData("how many sticks of butter in a cup", "2 sticks of butter", "1 US cup =", "2")]
    [InlineData("1 stick of butter in grams", "113.4 grams", "1 stick of butter =", "113.4")]
    [InlineData("stick of butter in oz", "4 ounces", "1 stick of butter =", "4")]
    [InlineData("2 sticks butter in cups", "1 US cup", "2 sticks of butter =", "1")]
    // A year is 365 days and a month a twelfth of one, and the card says so.
    [InlineData("how many weeks in a year", "52.14 weeks", "1 year = · A year is 365 days", "52.14")]
    [InlineData("1000 days in years", "2.74 years", "1000 days = · A year is 365 days", "2.74")]
    [InlineData("how many days in a month", "30.42 days", "1 month = · A month is 1/12 of a 365-day year", "30.42")]
    [InlineData("1 fortnight in days", "14 days", "1 fortnight =", "14")]
    // Amounts given, or asked for, in two units of a pair.
    [InlineData("5 ft 10 in to cm", "177.8 centimeters", "5 feet 10 inches =", "177.8")]
    [InlineData("5'10 in cm", "177.8 centimeters", "5 feet 10 inches =", "177.8")]
    [InlineData("6′2″ to m", "1.88 meters", "6 feet 2 inches =", "1.88")]
    [InlineData("5 lb 3 oz in kg", "2.353 kilograms", "5 pounds 3 ounces =", "2.353")]
    [InlineData("178 cm in feet and inches", "5 feet 10.08 inches", "178 centimeters =", "5 feet 10.08 inches")]
    [InlineData("182.88 cm in feet and inches", "6 feet", "182.9 centimeters =", "6 feet")]
    [InlineData("90 minutes in hours and minutes", "1 hour 30 minutes", "90 minutes =", "1 hour 30 minutes")]
    [InlineData("100 months in years and months", "8 years 4 months", "100 months = · A month is 1/12 of a 365-day year", "8 years 4 months")]
    [InlineData("10 inches to cm", "25.4 centimeters", "10 inches =", "25.4")]
    [InlineData("60 mph in km/h", "96.56 kilometers per hour", "60 miles per hour =", "96.56")]
    [InlineData("1.5 gb to mb", "1500 megabytes", "1.5 gigabytes =", "1500")]
    [InlineData("1,000 km in miles", "621.4 miles", "1000 kilometers =", "621.4")]
    public void AConversionShowsAsACardBelowTheSearch(string text, string title, string subtitle, string value) {
        var (device, window) = SuggestingPalette([]);
        using var ownedDevice = device;
        EnablePrivateAnswers(device);
        var answer = device.Query(Asking(window, text));

        Assert.Equal(PaletteRowKind.Search, answer.Groups[0].Rows[0].Kind);
        var card = CardOf(answer);
        Assert.Equal((PaletteCardKind.Conversion, title, subtitle, value), (card.Kind, card.Title, card.Subtitle, card.Value));
        Assert.Null(answer.GenerativeLookup);
        Assert.Null(answer.SuggestionAddress);
        Assert.Null(answer.WebLookup);
    }

    /// Digits grouped in threes by a comma or a space are one amount; a comma
    /// before any other run of digits is a decimal comma, and a point is only
    /// ever the decimal point.
    [Theory]
    [InlineData("1,000 km in miles", 1000)]
    [InlineData("1 000 km in miles", 1000)]
    [InlineData("12,345 km in miles", 12345)]
    [InlineData("1,000,000 m in km", 1_000_000)]
    [InlineData("1,000.5 km in miles", 1000.5)]
    [InlineData("1 000.5 km in miles", 1000.5)]
    [InlineData("0,5 km in m", 0.5)]
    [InlineData("0,500 km in m", 0.5)]
    [InlineData("1,5 km in m", 1.5)]
    [InlineData("3,14159 m in cm", 3.14159)]
    [InlineData("1.000 km in m", 1)]
    [InlineData("-40,5 c to f", -40.5)]
    [InlineData("how many miles in 1,000 km", 1000)]
    [InlineData("how many miles are in 1 000 km?", 1000)]
    [InlineData("1 1/2 cups to ml", 1.5)]
    [InlineData("1/3 cup in tbsp", 1.0 / 3)]
    [InlineData("-3/4 c to f", -0.75)]
    [InlineData("half a cup in tbsp", 0.5)]
    public void AnAmountReadsThousandsGroupsAndADecimalComma(string typed, double amount) {
        var conversion = UnitConversion.Of(typed);
        Assert.NotNull(conversion);
        Assert.Equal(amount, conversion.Amount);
    }

    [Theory]
    [InlineData("1,00,0 km in m")]
    [InlineData("1 00 km in m")]
    [InlineData("1,000,5 km in m")]
    [InlineData("1.000,5 km in m")]
    [InlineData("1/0 cup in tbsp")]
    [InlineData("1/2/3 cup in tbsp")]
    public void AnAmountWhoseGroupsDoNotReadAsksNoConversion(string typed) => Assert.Null(UnitConversion.Of(typed));

    [Theory]
    [InlineData("ounces to poundcake")]
    [InlineData("grams to teaspoons recipe")]
    [InlineData("5 grams of chicken to tsp")]
    [InlineData("5 grams chicken to tsp")]
    [InlineData("grams to tsp of chicken")]
    [InlineData("grams to grams")]
    [InlineData("grams to")]
    [InlineData("how many ounces in")]
    [InlineData("how many ounces in po")]
    [InlineData("how many ounces in pound cake")]
    [InlineData("how many ounces in 1,00,0 pounds")]
    [InlineData("1,00,0 grams to tsp")]
    [InlineData("grams to km")]
    [InlineData("how many people in pound")]
    [InlineData("https://example.org/grams to tsp")]
    [InlineData("1 in 3 people")]
    [InlineData("feet in a shoe")]
    [InlineData("second in a row")]
    [InlineData("miles per gallon")]
    [InlineData("cups per day of water")]
    [InlineData("how many steps to the moon")]
    [InlineData("tons of tabs")]
    [InlineData("stick")]
    [InlineData("selfie stick")]
    [InlineData("stick shift")]
    [InlineData("a ton of work")]
    [InlineData("months of the year")]
    [InlineData("year in review")]
    [InlineData("5 ft 10 in to kg")]
    [InlineData("5 lb 3 in to kg")]
    [InlineData("-5 cm in feet and inches")]
    [InlineData("the 2 times table")]
    [InlineData("square root symbol")]
    [InlineData("1,5 * 2")]
    [InlineData("15% tip")]
    [InlineData("percent sign")]
    [InlineData("what percent of people are left handed")]
    [InlineData("80 + 15% tax")]
    [InlineData("percentage change from 0 to 5")]
    [InlineData("20 is what percent")]
    [InlineData("5 km as % of 3 kg")]
    [InlineData("70 f as % of 100 f")]
    [InlineData("fractions as decimals")]
    [InlineData("what is a pound worth in ounces")]
    [InlineData("5 km")]
    [InlineData("iphone 15 to 16")]
    [InlineData("5 km in kg")]
    [InlineData("screen time")]
    [InlineData("time machine")]
    [InlineData("time in narnia")]
    [InlineData("20% off 80 shoes")]
    [InlineData("what is 20% of 80 shoes")]
    [InlineData("20% offer 80")]
    [InlineData("https://example.org/?q=20%25+of+80")]
    [InlineData("example.com 20% of 80")]
    public void TextThatAsksNoConversionOrTimeHasNoCard(string text) {
        var (session, space) = PaletteSession([]);
        using var device = new TestDevice(session);
        Assert.DoesNotContain(device.Query(Asking(device.Open(space), text)).Groups, group => group.Section == PaletteSection.Card);
    }

    [Theory]
    [InlineData("grams to tsp")]
    [InlineData("5 grams to tsp")]
    [InlineData("ask ode 5 grams to tsp")]
    [InlineData("5 tsp to grams")]
    [InlineData("how many grams in a cup")]
    [InlineData("how many grams in a US cup")]
    [InlineData("oz to fl oz")]
    public void MassAndVolumeAllowPrivateEnrichmentWithoutInventingValuesOrRequestingExternalServices(string text) {
        var (device, window) = SuggestingPalette([]);
        using (device) {
            Assert.False(PalettePreferences.Default.Offers(PaletteSource.AskOde));
            Assert.Null(device.Query(Asking(window, text)).GenerativeLookup);
            EnablePrivateAnswers(device);
            var question = Asking(window, text) with { Remote = ["unwanted external suggestion"] };
            var answer = device.Query(question);
            var card = CardOf(answer);

            Assert.Equal(PaletteRowKind.Search, answer.Groups[0].Rows[0].Kind);
            Assert.Equal(PaletteCardKind.Clarification, card.Kind);
            Assert.False(card.Kind.CopiesValue);
            Assert.False(card.Kind.LooksUpTerm);
            Assert.Null(card.Value);
            Assert.Null(card.Address);
            Assert.Null(card.Term);
            var lookup = Assert.IsType<PaletteGenerativeLookup>(answer.GenerativeLookup);
            Assert.Equal(GenerativeAnswerLookup.IsExplicit(text), lookup.IsExplicitRequest);
            Assert.True(answer.KeepsQueryPrivate);
            Assert.Null(answer.SuggestionAddress);
            Assert.Null(answer.WebLookup);
            Assert.Null(answer.DefinitionTerm);
            Assert.DoesNotContain(answer.Groups, group => group.Section == PaletteSection.SearchSuggestions);
            Assert.Null(UnitConversion.Of(text));

            string from = text.Contains("cup", StringComparison.Ordinal) ? "cup" : text.Contains("fl oz", StringComparison.Ordinal) ? "oz"
                : text.Contains("5 tsp", StringComparison.Ordinal) ? "tsp" : "grams";
            string to = from == "cup" ? "grams" : from == "oz" ? "fl oz" : from == "tsp" ? "grams" : "tsp";
            var interpretation = new PaletteInterpretation(PaletteInterpretationKind.Conversion, null, null, from, to, null);
            foreach (var result in new[] {
                new PaletteGenerativeResult(lookup, "999", PaletteGenerativeStatus.Answered),
                new PaletteGenerativeResult(lookup, null, PaletteGenerativeStatus.Answered, interpretation)
            }) {
                var enriched = device.Query(question with { Generative = result });
                Assert.Equal(PaletteCardKind.Clarification, CardOf(enriched).Kind);
                Assert.Null(CardOf(enriched).Value);
                Assert.True(enriched.KeepsQueryPrivate);
                Assert.Null(enriched.SuggestionAddress);
                Assert.Null(enriched.WebLookup);
                Assert.Null(enriched.DefinitionTerm);
                Assert.DoesNotContain(enriched.Groups, group => group.Section == PaletteSection.SearchSuggestions);
            }

            var preferences = device.Authority.Current.AppPreferences!;
            device.Send(new SetAppPreferences(device.Workspace, preferences with {
                Palette = preferences.Palette with {
                    Sources = [.. preferences.Palette.Sources.Select(choice => choice.Source == PaletteSource.Conversions
                        ? choice with { IsEnabled = false } : choice)]
                }
            }));
            Assert.DoesNotContain(device.Query(Asking(window, text)).Groups,
                group => group.Rows.Any(row => row.Card?.Kind == PaletteCardKind.Clarification));
        }
    }

    [Theory]
    [InlineData("time in tokyo", "Asia/Tokyo", "Tokyo")]
    [InlineData("what time is it in london?", "Europe/London", "London")]
    [InlineData("sydney time", "Australia/Sydney", "Sydney")]
    [InlineData("current time in san francisco", "America/Los_Angeles", "Los Angeles")]
    public void TheTimeSomewhereShowsNowThereAndHowFarAheadItIs(string text, string zone, string place) {
        var (session, space) = PaletteSession([]);
        using var device = new TestDevice(session);
        var card = CardOf(device.Query(Asking(device.Open(space), text)));

        Assert.Equal((PaletteCardKind.Time, zone, place, (string?)null), (card.Kind, card.Clock!.Zone, card.Clock.Place, card.Clock.FromZone));
        Assert.InRange(card.Clock.Instant, DateTimeOffset.UtcNow.AddMinutes(-5), DateTimeOffset.UtcNow.AddMinutes(1));
        var there = TimeZoneInfo.FindSystemTimeZoneById(zone).GetUtcOffset(card.Clock.Instant);
        int ahead = (int)(there - TimeZoneInfo.Local.GetUtcOffset(card.Clock.Instant)).TotalMinutes;
        Assert.Equal(ahead == 0 ? "Same time" : ahead > 0 ? "ahead" : "behind", card.Subtitle.Split(' ')[^1] is "time" ? "Same time"
            : card.Subtitle.Split(' ')[^1]);
    }

    [Fact]
    public void ATimeOfDayInOnePlaceShowsAsItFallsInAnother() {
        var (session, space) = PaletteSession([]);
        using var device = new TestDevice(session);
        var card = CardOf(device.Query(Asking(device.Open(space), "3pm new york time in tokyo")));

        Assert.Equal(("America/New_York", "New York", "Asia/Tokyo", "Tokyo"),
            (card.Clock!.FromZone, card.Clock.FromPlace, card.Clock.Zone, card.Clock.Place));
        var newYork = TimeZoneInfo.FindSystemTimeZoneById("America/New_York");
        Assert.Equal(15, TimeZoneInfo.ConvertTime(card.Clock.Instant, newYork).Hour);
        var tokyo = TimeZoneInfo.FindSystemTimeZoneById("Asia/Tokyo");
        int hours = (int)(tokyo.GetUtcOffset(card.Clock.Instant) - newYork.GetUtcOffset(card.Clock.Instant)).TotalHours;
        Assert.Equal($"{hours} hours ahead", card.Subtitle);
        Assert.Equal("9:30", CardOf(device.Query(Asking(device.Open(space), "9:30 pst to est"))).Clock!.Instant
            .ToOffset(TimeZoneInfo.FindSystemTimeZoneById("America/Los_Angeles").GetUtcOffset(DateTimeOffset.UtcNow)).ToString("H:mm"));
    }

    [Fact]
    public void AWordIsLookedUpInTheDictionaryAndItsEntryShowsAsACard() {
        var (session, space) = PaletteSession([]);
        using var device = new TestDevice(session);
        var window = device.Open(space);

        Assert.Equal("ephemeral", device.Query(Asking(window, "define ephemeral")).DefinitionTerm);
        Assert.Equal("ephemeral", device.Query(Asking(window, "what does ephemeral mean")).DefinitionTerm);
        Assert.Equal("serendipity", device.Query(Asking(window, "serendipity")).DefinitionTerm);
        foreach (string text in new[] { "github.com", "youtube", "albert einstein", "P@ssw0rd123", "24 * 7" })
            Assert.Null(device.Query(Asking(window, text)).DefinitionTerm);

        const string entry = "e·phem·er·al | əˈfem(ə)rəl | adjective lasting for a very short time: fashions are ephemeral.";
        var defined = device.Query(Asking(window, "define ephemeral") with { Definition = new("ephemeral", entry) });
        var card = CardOf(defined);
        Assert.Equal((PaletteCardKind.Definition, "e·phem·er·al", "əˈfem(ə)rəl", "ephemeral"), (card.Kind, card.Title, card.Subtitle, card.Term));
        Assert.StartsWith("adjective lasting", card.Body);
        Assert.Null(defined.DefinitionTerm);
        Assert.Equal(PaletteRowKind.Search, defined.Groups[0].Rows[0].Kind);
        // The Mac writes the plain word before its divided spelling.
        Assert.Equal("e·phem·er·al", CardOf(device.Query(Asking(window, "define ephemeral") with {
            Definition = new("ephemeral", "ephemeral " + entry)
        })).Title);

        // A Mac without its dictionary yet says so only when asked outright.
        Assert.Contains("downloading", CardOf(device.Query(Asking(window, "define ephemeral") with { Definition = new("ephemeral", null) })).Body);
        Assert.DoesNotContain(device.Query(Asking(window, "ephemeral") with { Definition = new("ephemeral", null) }).Groups,
            group => group.Section == PaletteSection.Card);
        // A definition for other text is not shown.
        Assert.DoesNotContain(device.Query(Asking(window, "define transient") with { Definition = new("ephemeral", entry) }).Groups,
            group => group.Section == PaletteSection.Card);
    }

    [Fact]
    public void ConversionsAndTheDictionaryEachTurnOff() {
        var (session, space) = PaletteSession([]);
        using var device = new TestDevice(session);
        var window = device.Open(space);
        var preferences = device.Authority.Current.AppPreferences ?? AppPreferences.Default;

        device.Send(new SetAppPreferences(device.Workspace, preferences with {
            Palette = preferences.Palette with {
                Sources = [.. preferences.Palette.Sources.Select(choice =>
                    choice.Source == PaletteSource.Conversions || choice.Source == PaletteSource.Dictionary ? choice with { IsEnabled = false } : choice)]
            }
        }));
        Assert.DoesNotContain(device.Query(Asking(window, "5 km in miles")).Groups, group => group.Section == PaletteSection.Card);
        Assert.DoesNotContain(device.Query(Asking(window, "time in tokyo")).Groups, group => group.Section == PaletteSection.Card);
        Assert.Null(device.Query(Asking(window, "define ephemeral")).DefinitionTerm);
    }

    /// The card `answer` shows below the search.
    private static PaletteCard CardOf(PaletteAnswer answer) {
        int search = answer.Groups.ToList().FindIndex(group => group.Rows.Any(row => row.Kind == PaletteRowKind.Search));
        int card = answer.Groups.ToList().FindIndex(group => group.Section == PaletteSection.Card);
        Assert.True(card > search && search >= 0, "The card shows below the search.");
        return Assert.Single(answer.Groups[card].Rows).Card!;
    }
}
