using System.Globalization;
using System.Text.RegularExpressions;

using OdeCore.Contracts;

namespace OdeCore.Domain;

/// A measurement a person typed and asked for in another unit of the same
/// kind, such as "5 km in miles", "72 f to c", "convert 2 cups to ml",
/// "how many ounces in a pound" or "tbsp in a cup", and its answer, worked
/// out on the device: length, mass, volume, temperature, speed, area, data
/// and duration.
internal sealed partial class UnitConversion {
    #region Types

    /// A unit: its kind, the names a person types for it, what one of it is
    /// in its kind's base unit, the offset temperatures add, and how the
    /// answer names it, once and for any other amount. A name that also
    /// abbreviates a unit of another kind, as "oz" does the fluid ounce,
    /// names that `ChoiceAlternative` beside a unit of its kind, and
    /// `ChoiceQualifier` tells this reading apart where both are offered. A unit
    /// whose names are `Everyday` words, as "tons of tabs" uses them, names a
    /// unit in prose only after a number. `Assumption` says what an answer in
    /// a unit of no single length, as a year, takes it to be. `DefinedBy`
    /// names the standard that defines a measure only it uses, as US
    /// customary does the US cup and a stick of butter; a unit every system
    /// shares, as the milliliter or the pound, names none.
    private sealed record Unit(string Kind, string[] Names, double Scale, double Offset, string One, string Many,
        int ChoiceOrder = 0, string? ChoiceAlternative = null, string? ChoiceQualifier = null, bool Everyday = false,
        string? Assumption = null, Reading? Setting = null, Standard? DefinedBy = null);

    /// The standards that define measures only they use.
    private enum Standard { US, Imperial, Metric }

    /// The names of a unit that read by the measurement system setting, as
    /// "cup" does and "US cup" does not, and the unit each system other than
    /// US customary reads them as.
    private sealed record Reading(string[] Names, IReadOnlyDictionary<MeasurementSystem, string> Units);

    private sealed record SourceUnit(Unit Unit, int Start, int Length);

    /// What a typed request asks: an amount of one unit in another, how the
    /// amount was given when that was in two units, the pair of units the
    /// answer is given in, as "feet and inches", when it asks for two, and
    /// whether each unit was named by a word that reads by the measurement
    /// system setting.
    private sealed record Request(double Amount, Unit From, Unit To, string? Asked = null, Pair? Into = null, bool GenericFrom = false,
        bool GenericTo = false);

    /// Two units people give and ask for together, the larger first, as feet and inches.
    private sealed record Pair(Unit Major, Unit Minor);

    #endregion

    #region Static Variables

    /// The longest text read as a conversion.
    private const int MaximumLength = 80;

    /// An amount the conversion grammars read, then a space where a word
    /// follows: a fraction, as "1/2" or "1 1/2", digits with any run of
    /// space, comma or point groups, which `ReadAmount` reads, or a half, as
    /// "half a" or "a half". Fractions come first, so "1/2 cup" never reads
    /// as one of a unit called "/2 cup"; a unit never starts with a digit,
    /// so a group never takes the start of one.
    private const string AmountSyntax = @"(?:(?<amount>[-+]?(?:\d+\s+\d+/\d+|\d+/\d+|\d+(?:[ .,]\d+)*))\s*|(?<half>(?:an?\s+)?half(?:\s+an?)?)\s+)";

    /// The characters a unit name is typed in.
    private const string UnitSyntax = @"[a-z°""'/²0-9 ]+?";

    private static readonly Unit[] Units = [
        new("length", ["mm", "millimeter", "millimeters", "millimetre", "millimetres"], 0.001, 0, "millimeter", "millimeters"),
        new("length", ["cm", "centimeter", "centimeters", "centimetre", "centimetres"], 0.01, 0, "centimeter", "centimeters"),
        new("length", ["m", "meter", "meters", "metre", "metres"], 1, 0, "meter", "meters", ChoiceOrder: 1),
        new("length", ["km", "kilometer", "kilometers", "kilometre", "kilometres", "kms"], 1000, 0, "kilometer", "kilometers", ChoiceOrder: 4),
        new("length", ["in", "inch", "inches", "\""], 0.0254, 0, "inch", "inches", ChoiceOrder: 3),
        new("length", ["ft", "foot", "feet", "'"], 0.3048, 0, "foot", "feet", ChoiceOrder: 2),
        new("length", ["yd", "yard", "yards"], 0.9144, 0, "yard", "yards"),
        new("length", ["mi", "mile", "miles"], 1609.344, 0, "mile", "miles"),
        new("length", ["nmi", "nautical mile", "nautical miles"], 1852, 0, "nautical mile", "nautical miles"),
        new("mass", ["mg", "milligram", "milligrams"], 0.000001, 0, "milligram", "milligrams"),
        new("mass", ["g", "gram", "grams", "gr"], 0.001, 0, "gram", "grams", ChoiceOrder: 3),
        new("mass", ["kg", "kilogram", "kilograms", "kilo", "kilos", "kgs"], 1, 0, "kilogram", "kilograms", ChoiceOrder: 2),
        new("mass", ["t", "tonne", "tonnes", "metric ton", "metric tons"], 1000, 0, "tonne", "tonnes"),
        // A ton is the US short ton, as Apple's Calculator and CLDR define it; the card names it.
        new("mass", ["ton", "tons", "short ton", "short tons", "us ton", "us tons"], 907.18474, 0, "US ton", "US tons", Everyday: true,
            Setting: Reads(["ton", "tons"], uk: "uk ton", metric: "tonne"), DefinedBy: Standard.US),
        new("mass", ["uk ton", "uk tons"], 1016.0469088, 0, "UK ton", "UK tons", DefinedBy: Standard.Imperial),
        new("mass", ["long ton", "long tons"], 1016.0469088, 0, "long ton", "long tons", DefinedBy: Standard.Imperial),
        // The weight a US stick of butter reads as beside a weight: 4 ounces.
        new("mass", ["stick of butter by weight", "sticks of butter by weight"], 0.1133980925, 0, "stick of butter", "sticks of butter",
            Everyday: true, DefinedBy: Standard.US),
        new("mass", ["oz", "ounce", "ounces"], 0.028349523125, 0, "ounce", "ounces",
            ChoiceAlternative: "fl oz", ChoiceQualifier: "weight"),
        new("mass", ["lb", "lbs", "pound", "pounds"], 0.45359237, 0, "pound", "pounds", ChoiceOrder: 1),
        new("mass", ["st", "stone", "stones"], 6.35029318, 0, "stone", "stone", ChoiceOrder: 4),
        new("volume", ["ml", "milliliter", "milliliters", "millilitre", "millilitres"], 0.001, 0, "milliliter", "milliliters"),
        new("volume", ["cl", "centiliter", "centiliters", "centilitre", "centilitres"], 0.01, 0, "centiliter", "centiliters"),
        new("volume", ["l", "liter", "liters", "litre", "litres"], 1, 0, "liter", "liters", ChoiceOrder: 4),
        // These existing volume factors are US customary, not Imperial or metric cooking measures.
        new("volume", ["tsp", "teaspoon", "teaspoons", "us tsp", "us teaspoon", "us teaspoons"], 0.00492892159375, 0, "US teaspoon", "US teaspoons",
            Setting: Reads(["tsp", "teaspoon", "teaspoons"], uk: "metric teaspoon", metric: "metric teaspoon"), DefinedBy: Standard.US),
        new("volume", ["tbsp", "tablespoon", "tablespoons", "us tbsp", "us tablespoon", "us tablespoons"], 0.01478676478125, 0, "US tablespoon", "US tablespoons",
            Setting: Reads(["tbsp", "tablespoon", "tablespoons"], uk: "metric tablespoon", metric: "metric tablespoon"), DefinedBy: Standard.US),
        new("volume", ["fl oz", "fl. oz", "fl. oz.", "floz", "fluid ounce", "fluid ounces", "us fl oz", "us fl. oz", "us fl. oz.", "us floz", "us fluid ounce", "us fluid ounces"], 0.0295735295625, 0, "US fluid ounce", "US fluid ounces",
            Setting: Reads(["fl oz", "fl. oz", "fl. oz.", "floz", "fluid ounce", "fluid ounces"], uk: "imperial fl oz", metric: "imperial fl oz"),
            DefinedBy: Standard.US),
        new("volume", ["cup", "cups", "us cup", "us cups"], 0.2365882365, 0, "US cup", "US cups", ChoiceOrder: 1,
            Setting: Reads(["cup", "cups"], uk: "metric cup", metric: "metric cup"), DefinedBy: Standard.US),
        // The 240 mL cup of US nutrition labels (21 CFR 101.9), only when named.
        new("volume", ["us legal cup", "us legal cups", "legal cup", "legal cups"], 0.24, 0, "US legal cup", "US legal cups",
            DefinedBy: Standard.US),
        // A US stick of butter names its ingredient, so it reads as half a US cup beside a
        // volume and as 4 ounces beside a weight; the bare word "stick" is no unit.
        new("volume", ["stick of butter", "sticks of butter", "stick butter", "sticks butter"], 0.11829411825, 0, "stick of butter",
            "sticks of butter", ChoiceAlternative: "stick of butter by weight", Everyday: true, DefinedBy: Standard.US),
        new("volume", ["pt", "pint", "pints", "us pt", "us pint", "us pints"], 0.473176473, 0, "US pint", "US pints", ChoiceOrder: 2,
            Setting: Reads(["pt", "pint", "pints"], uk: "imperial pint", metric: "imperial pint"), DefinedBy: Standard.US),
        new("volume", ["qt", "quart", "quarts", "us qt", "us quart", "us quarts"], 0.946352946, 0, "US quart", "US quarts",
            Setting: Reads(["qt", "quart", "quarts"], uk: "imperial quart", metric: "imperial quart"), DefinedBy: Standard.US),
        new("volume", ["gal", "gallon", "gallons", "us gal", "us gallon", "us gallons"], 3.785411784, 0, "US gallon", "US gallons", ChoiceOrder: 3,
            Setting: Reads(["gal", "gallon", "gallons"], uk: "imperial gallon", metric: "imperial gallon"), DefinedBy: Standard.US),
        // The kitchen measures UK and metric settings read cups, spoons, pints and gallons as.
        new("volume", ["metric cup", "metric cups"], 0.25, 0, "metric cup", "metric cups", DefinedBy: Standard.Metric),
        new("volume", ["metric tablespoon", "metric tablespoons", "metric tbsp"], 0.015, 0, "metric tablespoon", "metric tablespoons",
            DefinedBy: Standard.Metric),
        new("volume", ["metric teaspoon", "metric teaspoons", "metric tsp"], 0.005, 0, "metric teaspoon", "metric teaspoons",
            DefinedBy: Standard.Metric),
        new("volume", ["imperial fl oz", "imperial fluid ounce", "imperial fluid ounces", "uk fl oz", "uk fluid ounce", "uk fluid ounces"],
            0.0284130625, 0, "imperial fluid ounce", "imperial fluid ounces", DefinedBy: Standard.Imperial),
        new("volume", ["imperial pint", "imperial pints", "uk pint", "uk pints"], 0.56826125, 0, "imperial pint", "imperial pints",
            DefinedBy: Standard.Imperial),
        new("volume", ["imperial quart", "imperial quarts", "uk quart", "uk quarts"], 1.1365225, 0, "imperial quart", "imperial quarts",
            DefinedBy: Standard.Imperial),
        new("volume", ["imperial gallon", "imperial gallons", "uk gallon", "uk gallons"], 4.54609, 0, "imperial gallon", "imperial gallons",
            DefinedBy: Standard.Imperial),
        new("temperature", ["c", "°c", "celsius", "centigrade", "degrees celsius", "degrees c"], 1, 273.15, "degree Celsius",
            "degrees Celsius", ChoiceOrder: 1),
        new("temperature", ["f", "°f", "fahrenheit", "degrees fahrenheit", "degrees f"], 5.0 / 9, 459.67 * 5 / 9, "degree Fahrenheit",
            "degrees Fahrenheit", ChoiceOrder: 2),
        new("temperature", ["k", "kelvin", "kelvins"], 1, 0, "kelvin", "kelvins", ChoiceOrder: 3),
        new("speed", ["m/s", "mps", "meters per second", "metres per second"], 1, 0, "meter per second", "meters per second", ChoiceOrder: 3),
        new("speed", ["km/h", "kmh", "kph", "kmph", "kilometers per hour", "kilometres per hour"], 1000.0 / 3600, 0, "kilometer per hour",
            "kilometers per hour", ChoiceOrder: 1),
        new("speed", ["mph", "miles per hour"], 1609.344 / 3600, 0, "mile per hour", "miles per hour", ChoiceOrder: 2),
        new("speed", ["kn", "kt", "knot", "knots"], 1852.0 / 3600, 0, "knot", "knots", ChoiceOrder: 4),
        new("area", ["m2", "m²", "sq m", "square meter", "square meters", "square metre", "square metres"], 1, 0, "square meter",
            "square meters", ChoiceOrder: 1),
        new("area", ["km2", "km²", "sq km", "square kilometer", "square kilometers", "square kilometre", "square kilometres"], 1_000_000, 0,
            "square kilometer", "square kilometers"),
        new("area", ["ft2", "ft²", "sq ft", "sqft", "square foot", "square feet"], 0.09290304, 0, "square foot", "square feet", ChoiceOrder: 2),
        new("area", ["mi2", "mi²", "sq mi", "square mile", "square miles"], 2_589_988.110336, 0, "square mile", "square miles"),
        new("area", ["ha", "hectare", "hectares"], 10_000, 0, "hectare", "hectares", ChoiceOrder: 4),
        new("area", ["acre", "acres", "ac"], 4046.8564224, 0, "acre", "acres", ChoiceOrder: 3),
        new("data", ["b", "byte", "bytes"], 1, 0, "byte", "bytes"),
        new("data", ["kb", "kilobyte", "kilobytes"], 1e3, 0, "kilobyte", "kilobytes"),
        new("data", ["mb", "megabyte", "megabytes"], 1e6, 0, "megabyte", "megabytes", ChoiceOrder: 1),
        new("data", ["gb", "gigabyte", "gigabytes"], 1e9, 0, "gigabyte", "gigabytes", ChoiceOrder: 2),
        new("data", ["tb", "terabyte", "terabytes"], 1e12, 0, "terabyte", "terabytes"),
        new("data", ["kib", "kibibyte", "kibibytes"], 1024, 0, "kibibyte", "kibibytes", ChoiceOrder: 3),
        new("data", ["mib", "mebibyte", "mebibytes"], 1_048_576, 0, "mebibyte", "mebibytes", ChoiceOrder: 4),
        new("data", ["gib", "gibibyte", "gibibytes"], 1_073_741_824, 0, "gibibyte", "gibibytes"),
        new("data", ["tib", "tebibyte", "tebibytes"], 1_099_511_627_776, 0, "tebibyte", "tebibytes"),
        new("duration", ["s", "sec", "secs", "second", "seconds"], 1, 0, "second", "seconds"),
        new("duration", ["min", "mins", "minute", "minutes"], 60, 0, "minute", "minutes", ChoiceOrder: 1),
        new("duration", ["h", "hr", "hrs", "hour", "hours"], 3600, 0, "hour", "hours", ChoiceOrder: 2),
        new("duration", ["d", "day", "days"], 86_400, 0, "day", "days", ChoiceOrder: 3),
        new("duration", ["wk", "wks", "week", "weeks"], 604_800, 0, "week", "weeks", ChoiceOrder: 4),
        new("duration", ["fortnight", "fortnights"], 1_209_600, 0, "fortnight", "fortnights"),
        // A year is 365 days, as Apple's Calculator and Google take it, and a month a twelfth of one.
        new("duration", ["mo", "mos", "month", "months"], 2_628_000, 0, "month", "months", Everyday: true,
            Assumption: "A month is 1/12 of a 365-day year"),
        new("duration", ["yr", "yrs", "year", "years"], 31_536_000, 0, "year", "years", Everyday: true,
            Assumption: "A year is 365 days"),
    ];

    // One longest-first catalog matcher owns complete unit spans, including qualified aliases.
    // Apostrophe-linked word fragments are not units; surrounding quotation marks still are allowed.
    private static readonly Regex UnitNames = new(@"(?<![\p{L}\p{N}])(?<![\p{L}\p{N}]['’])(?:"
        + string.Join("|", Units.SelectMany(unit => unit.Names).OrderByDescending(name => name.Length).Select(Regex.Escape))
        + @")(?![\p{L}\p{N}])(?!['’][\p{L}\p{N}])", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

    /// The pairs of units people give and ask for together, as "5 ft 10 in"
    /// or "in feet and inches". After `Units`, which they name.
    private static readonly Pair[] Pairs = [Paired("foot", "inch"), Paired("pound", "ounce"), Paired("stone", "pound"),
        Paired("hour", "minute"), Paired("minute", "second"), Paired("year", "month"), Paired("week", "day")];

    #endregion

    #region Variables

    /// The amount as typed.
    public double Amount { get; }

    /// The answer, in the asked unit.
    public double Value { get; }

    /// The answer as the card shows and copies it: about four significant
    /// digits, without trailing zeros, or both units of a pair it was asked in.
    public string Answer => into is { } pair ? Split(pair) : Format(Value);

    /// What was asked, written out, such as "5 kilometers" or "5 feet 10 inches".
    public string Asked => asked ?? $"{Format(Amount)} {Named(from, Amount)}";

    /// The answer with its unit, such as "3.107 miles" or "5 feet 10.08 inches".
    public string Answered => into is not null ? Answer : $"{Answer} {Named(to, Value)}{(qualifier is null ? "" : $" ({qualifier})")}";

    /// What was asked as the card shows it, with the length the answer takes
    /// a unit of no single length to be, such as "1 year = · A year is 365 days".
    public string Subtitle => (from.Assumption ?? to.Assumption) is { } assumption ? $"{Asked} = · {assumption}" : $"{Asked} =";

    private readonly Unit from;
    private readonly Unit to;
    private readonly string? qualifier;
    private readonly string? asked;
    private readonly Pair? into;

    #endregion

    #region Constructors

    private UnitConversion(double amount, Unit from, Unit to, string? qualifier = null, string? asked = null, Pair? into = null) {
        Amount = amount;
        this.from = from;
        this.to = to;
        this.qualifier = qualifier;
        this.asked = asked;
        this.into = into;
        double baseValue = amount * from.Scale + from.Offset;
        Value = (baseValue - to.Offset) / to.Scale;
    }

    #endregion

    #region Actions - Reading

    /// The conversion `typed` asks for in `system`, US customary unless
    /// named, or null when it names no two known units of the same kind, or
    /// the same unit twice. A bare unit ratio uses one.
    public static UnitConversion? Of(string typed, MeasurementSystem? system = null) =>
        ReadRequest(typed) is { } request && request.From.Kind == request.To.Kind ? Converted(request, system ?? MeasurementSystem.US) : null;

    /// Mass and volume require an ingredient's density, never an assumed water
    /// equivalent. This classification produces no numeric conversion.
    public static bool NeedsIngredient(string typed) => ReadRequest(typed) is { } request
        && (request.From.Kind == "mass" && request.To.Kind == "volume"
            || request.From.Kind == "volume" && request.To.Kind == "mass");

    internal static PaletteCard IngredientClarification(string source) =>
        ReadRequest(source) is { } request && (request.From.ChoiceAlternative is not null || request.To.ChoiceAlternative is not null)
            ? PaletteInterpretation.Clarification("Do you mean weight ounces or US fluid ounces?")
            : PaletteInterpretation.Clarification("Supply the ingredient’s weight per measure or a label ratio.");

    /// Resolve source-grounded fields directly against the existing catalog, never synthesized prose.
    /// Both quoted units read beside each other as typed rules read them, so an ounce
    /// beside a volume is a fluid ounce here too, and each source occurrence follows.
    /// When that reading does not ground, as with a named material, the weight reading's
    /// clarification stands.
    internal static PaletteCard? Resolve(string source, string? amountQuote, string? fromQuote, string? toQuote, string? ingredient,
        string? densityQuote = null) {
        if (Regional().IsMatch(source))
            return PaletteInterpretation.Clarification("Imperial and regional cooking measures aren’t supported.");
        if (QuotedPair(SourceUnits(source), fromQuote, toQuote) is not { } quoted) return null;
        var (from, to) = Paired(quoted.From, quoted.To) ?? (quoted.From, quoted.To);
        var sourceUnits = quoted.Units.Select(unit => unit.Unit == quoted.From ? unit with { Unit = from }
            : unit.Unit == quoted.To ? unit with { Unit = to } : unit).ToArray();
        if (from.Kind == to.Kind) return ResolveAmount(source, amountQuote, from, to, sourceUnits)
            ?? (quoted.From.Kind != quoted.To.Kind ? ResolveDimensions(quoted.From, quoted.To, null) : null);
        // Same-dimension arithmetic does not use material. Supplied density binds
        // applicability through the complete typed syntax, not a model's material field.
        if (densityQuote is not null) return ResolveDensity(source, amountQuote, from, to, densityQuote)
            ?? ResolveDimensions(from, to, PaletteInterpretation.Quoted(source, ingredient) ? ingredient : null);
        if (ingredient is not null && !PaletteInterpretation.Quoted(source, ingredient)) return null;
        return ResolveDimensions(from, to, ingredient);
    }

    /// The units a model quoted, each a catalog unit the source holds, with the
    /// source's units; null when either is missing, or the same unit is quoted
    /// twice where the source holds it once.
    private static (Unit From, Unit To, IReadOnlyList<SourceUnit> Units)? QuotedPair(IReadOnlyList<SourceUnit> sourceUnits,
        string? fromQuote, string? toQuote) {
        var from = QuotedUnit(sourceUnits, fromQuote);
        var to = QuotedUnit(sourceUnits, toQuote);
        if (from is null || to is null || from == to && sourceUnits.Count(unit => unit.Unit == from) < 2) return null;
        return (from, to, sourceUnits);
    }

    private static PaletteCard? ResolveDimensions(Unit from, Unit to, string? ingredient) {
        if (from.Kind is not ("mass" or "volume") || to.Kind is not ("mass" or "volume")) return null;
        if (from.ChoiceAlternative is not null || to.ChoiceAlternative is not null)
            return PaletteInterpretation.Clarification("Do you mean weight ounces or US fluid ounces?");
        return PaletteInterpretation.Clarification(ingredient is null
            ? "Supply the ingredient’s weight per measure or a label ratio."
            : $"Supply the weight per measure for {ingredient}.");
    }

    /// A supplied ratio is executable only in a complete conversion + label statement.
    /// Applicability is limited to an unqualified label for the request's single material;
    /// arbitrary label prose, corrections and denominator qualifiers require clarification.
    /// No model-normalized factors, material databases or implicit water equivalence.
    private static PaletteCard? ResolveDensity(string source, string? amountQuote, Unit from, Unit to, string quote) {
        if (from.Kind is not ("mass" or "volume") || to.Kind is not ("mass" or "volume") || from.Kind == to.Kind
            || from.ChoiceAlternative is not null || to.ChoiceAlternative is not null
            || ReadDensity(source, quote) is not { } density) return null;
        string? request = DensityRequest(source, quote, from, to);
        if (request is null) return PaletteInterpretation.Clarification(
            "Use one matching label ratio.");
        double? amount = DirectedAmount(request, amountQuote, from, to, SourceUnits(request));
        if (amount is null) return null;
        double value = from.Kind == "mass" ? amount.Value * from.Scale / density / to.Scale
            : amount.Value * from.Scale * density / to.Scale;
        if (!double.IsFinite(value)) return null;
        return PaletteInterpretation.Card(PaletteCardKind.Conversion, $"{Format(value)} {Named(to, value)}",
            $"{Format(amount.Value)} {Named(from, amount.Value)} = · Using your supplied density: {quote}", Format(value));
    }

    /// Every character belongs either to the bounded request or to its entire ratio.
    /// A material is one explicit name, not free-form applicability prose. Named labels
    /// (even apparently matching ones) and extra clauses are deliberately unsupported.
    private static string? DensityRequest(string source, string quote, Unit from, Unit to) {
        if (source.Length > 320 || source.Any(char.IsControl)) return null;
        var match = SuppliedDensity().Match(source);
        return match.Success && match.Groups["ratio"].Value.Equals(quote, StringComparison.OrdinalIgnoreCase)
            && Find(match.Groups["from"].Value.ToLowerInvariant()) == from
            && Find(match.Groups["to"].Value.ToLowerInvariant()) == to
            ? match.Groups["request"].Value : null;
    }

    [GeneratedRegex(@"\A\s*(?<request>(?:convert\s+)?[-+]?\d+(?:[ .,]\d+)*\s+(?<from>[a-z. ]+?)(?:\s+of\s+[\p{L}]+)?\s+(?:to|into|in|as)\s+(?<to>[a-z. ]+?))\s*;\s*(?:(?:(?:the\s+)?(?:package|label)\s+says|density:)\s+)?(?<ratio>[^;\r\n]+?)\s*\z",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex SuppliedDensity();

    private static double? ReadDensity(string source, string quote) {
        if (!PaletteInterpretation.Quoted(source, quote)) return null;
        int start = source.IndexOf(quote, StringComparison.OrdinalIgnoreCase);
        if (start < 0 || source.IndexOf(quote, start + quote.Length, StringComparison.OrdinalIgnoreCase) >= 0) return null;
        var ratioUnits = SourceUnits(quote);
        if (ratioUnits.Count != 2 || ratioUnits[0].Unit.Kind != "mass" || ratioUnits[1].Unit.Kind != "volume"
            || ratioUnits[0].Unit.ChoiceAlternative is not null) return null;
        var weight = ratioUnits[0];
        var volume = ratioUnits[1];
        if (PaletteInterpretation.NumberBefore(quote, weight.Start) is not { Start: 0 } number || number.Value <= 0
            || PaletteInterpretation.QuotedNumber(source, number.Quote, quote) != number.Value
            || !quote[(weight.Start + weight.Length)..volume.Start].Trim().Equals("per", StringComparison.OrdinalIgnoreCase)
            || quote[(volume.Start + volume.Length)..].Trim().Length != 0) return null;
        double density = number.Value * weight.Unit.Scale / volume.Unit.Scale;
        return double.IsFinite(density) && density > 0 ? density : null;
    }

    private static PaletteCard? ResolveAmount(string source, string? amountQuote, Unit from, Unit to,
        IReadOnlyList<SourceUnit> sourceUnits) {
        if (amountQuote is null && (from.Offset != 0 || to.Offset != 0))
            return PaletteInterpretation.Clarification("What temperature are you converting?");
        double? amount = DirectedAmount(source, amountQuote, from, to, sourceUnits);
        if (amount is null) return null;
        var conversion = new UnitConversion(amount.Value, from, to);
        return double.IsFinite(conversion.Value)
            ? PaletteInterpretation.Card(PaletteCardKind.Conversion, conversion.Answered, conversion.Subtitle, conversion.Answer) : null;
    }

    /// A model may use a catalog alias, but that exact unit must also be present in the source.
    private static Unit? QuotedUnit(IReadOnlyList<SourceUnit> sourceUnits, string? proposed) {
        if (proposed is null || proposed.Length > 80 || Find(proposed.ToLowerInvariant()) is not { } unit) return null;
        return sourceUnits.Any(occurrence => occurrence.Unit == unit) ? unit : null;
    }

    private static IReadOnlyList<SourceUnit> SourceUnits(string source) {
        string text = source.ToLowerInvariant();
        return UnitNames.Matches(text).Where(match => !UnitQualifier().IsMatch(text[..match.Index]))
            .Select(match => new SourceUnit(Find(match.Value)!, match.Index, match.Length)).ToArray();
    }

    // A qualifier not consumed by the full catalog alias cannot be silently discarded.
    [GeneratedRegex(@"\b(?:fluid|nautical|square|cubic|troy|survey|metric|us)\s+$", RegexOptions.CultureInvariant)]
    private static partial Regex UnitQualifier();

    /// A single whole-source quantity must adjoin its source unit, and a directed
    /// clause must name the target. Unit membership alone never authorizes direction.
    private static double? DirectedAmount(string source, string? quote, Unit from, Unit to, IReadOnlyList<SourceUnit> units) {
        var quantities = units.Select(unit => (Unit: unit, Number: PaletteInterpretation.NumberBefore(source, unit.Start)))
            .Where(quantity => quantity.Number is not null).ToArray();
        if (quantities.Length != 1 || quantities[0].Unit.Unit != from) return null;
        var origin = quantities[0].Unit;
        var number = quantities[0].Number!.Value;
        if (!WholeQuantityPrefix(source[..number.Start])) return null;
        int end = origin.Start + origin.Length;
        if (TargetFirstRequest(source, number.Start, end, origin, to, units))
            return QuotedQuantity(source, quote, from, to, number, end);
        var targets = units.Where(unit => unit.Start >= end && DirectedUnit().IsMatch(source[end..unit.Start])).ToArray();
        if (targets.Length != 1 || targets[0].Unit != to) return null;
        var target = targets[0];
        if (!WholeQuantityPrefix(source[end..target.Start])
            || !WholeConversionClause(source, number.Start, end, target, from.Kind != to.Kind)) return null;
        int directionStart = end + DirectedUnit().Match(source[end..target.Start]).Index;
        // The catalog also recognizes the connector "in" as inches. Only that
        // exact connector occurrence may sit between the two requested units.
        if (units.Any(unit => unit != origin && unit != target
            && !(unit.Start == directionStart && source.Substring(unit.Start, unit.Length).Equals("in", StringComparison.OrdinalIgnoreCase))))
            return null;
        return QuotedQuantity(source, quote, from, to, number, end);
    }

    /// Collapse only the verified quantity and target spans. Every other character
    /// must belong to the bounded request grammar, including text after the target.
    /// Unsupported arithmetic and free-form instructions abstain rather than silently
    /// converting a subexpression. Density requests already own a single material name.
    private static bool WholeConversionClause(string source, int numberStart, int end, SourceUnit target, bool density) {
        if (source.Length > 320 || source.Any(char.IsControl)) return false;
        string relation = source[end..target.Start];
        if (density) relation = DensityMaterial().Replace(relation, " ");
        if (MeasurementRelation().IsMatch(relation)) relation = " to ";
        string opening = MeasurementOpening().Replace(source[..numberStart], "Convert ");
        string clause = opening + "\u0001" + relation + "\u0002" + source[(target.Start + target.Length)..];
        return ConversionClause().IsMatch(PrecisionMetadata().Replace(clause, " "));
    }

    // These neutral scaffolds retain the verified quantity and both units. They
    // cannot consume an arithmetic modifier or a second instruction.
    [GeneratedRegex(@"\A\s*(?:I(?:['’]m|\s+am)\s+(?:measuring|reading)|(?:the|my)\s+(?:[\p{L}]+\s+){0,2}(?:room|thermometer|sensor)\s+(?:reads|is\s+reading))\s+\z",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex MeasurementOpening();

    [GeneratedRegex(@"\A\s*[;,]\s*(?:(?:tell|show)\s+me\s+the\s+equivalent\s+(?:weight|distance|temperature)\s+(?:in|as)|(?:express|convert)\s+that\s+(?:in|to|as))\s+\z",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex MeasurementRelation();

    [GeneratedRegex(@"\A\s*of\s+[\p{L}]+\s+", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex DensityMaterial();

    [GeneratedRegex(@"\A[\s,]*(?:please\s+)?(?:(?:can|could|would)\s+you\s+)?(?:(?:convert|express|change|turn)\s+|(?:what['’]s|what\s+is|how\s+much\s+is)\s+|I\s+have\s+)?(?:my\s+|[\p{L}]+['’]s\s+)?\x01(?:\s+(?:route|worth))?\s*(?:(?:in|into|to|as)\s+|[;,.?]\s*how\s+many\s+)\x02[\s,]*(?:(?:is\s+that|for\s+me)\s*)?(?:please\s*)?[?.!]?\s*\z",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex ConversionClause();

    /// Prior numeric components cannot be discarded in favor of the final literal.
    /// Precision metadata is not part of the source amount, wherever it is written.
    private static bool WholeQuantityPrefix(string prefix) {
        string quantityPrefix = PrecisionMetadata().Replace(prefix, " ");
        return !PaletteInterpretation.HasNumber(quantityPrefix) && !CompoundQuantityEnding().IsMatch(quantityPrefix);
    }

    [GeneratedRegex(@"\b(?:rounded?\s+to|to)\s+\d+\s+(?:decimal\s+places?|decimals?|significant\s+(?:figures?|digits?))\b", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex PrecisionMetadata();

    [GeneratedRegex(@"(?:[%*/^×÷=]|\b(?:of|off|plus|minus|times|over|squared|cubed))\s*$", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex CompoundQuantityEnding();

    /// A target-first relational request must own the complete clause, not just
    /// mention two units. The quantity still binds to its adjoining source unit.
    private static bool TargetFirstRequest(string source, int numberStart, int end, SourceUnit origin, Unit to,
        IReadOnlyList<SourceUnit> units) {
        if (units.Count != 2 || units[1] != origin || units[0].Unit != to) return false;
        var target = units[0];
        return TargetRequestOpening().IsMatch(source[..target.Start])
            && TargetRequestRelation().IsMatch(source[(target.Start + target.Length)..numberStart])
            && RequestEnding().IsMatch(source[end..]);
    }

    [GeneratedRegex(@"\A\s*(?:I\s+need|give\s+me|show\s+me)\s+\z", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex TargetRequestOpening();

    [GeneratedRegex(@"\A\s+for\s+\z", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex TargetRequestRelation();

    [GeneratedRegex(@"\A\s*(?:please\s*)?[?.!]?\s*\z", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex RequestEnding();

    private static double? QuotedQuantity(string source, string? quote, Unit from, Unit to,
        (string Quote, double Value, int Start) number, int end) {
        bool article = number.Quote.Equals("a", StringComparison.OrdinalIgnoreCase)
            || number.Quote.Equals("an", StringComparison.OrdinalIgnoreCase);
        if (article && (quote is null || quote == "1") && from.Offset == 0 && to.Offset == 0) return 1;
        string quantity = source[number.Start..end];
        return quote is not null && (quote.Equals(number.Quote, StringComparison.OrdinalIgnoreCase)
            || quote.Equals(quantity, StringComparison.OrdinalIgnoreCase)) ? number.Value : null;
    }

    [GeneratedRegex(@"(?:\b(?:in|into|to|as)\s+|[;,.?]\s*how\s+many\s+)$", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex DirectedUnit();

    /// A complete two-unit temperature direction with no amount needs clarification,
    /// even when curated conversion help leads Return. Never synthesize temperature one.
    internal static bool NeedsTemperatureAmount(string source) {
        if (PaletteInterpretation.HasNumber(source) || Regional().IsMatch(source)) return false;
        var units = SourceUnits(source);
        return units.Count == 2 && units.All(unit => unit.Unit.Kind == "temperature")
            && DirectedUnit().IsMatch(source[(units[0].Start + units[0].Length)..units[1].Start]);
    }

    internal static bool IsBareMeasurement(string source) {
        var match = BareMeasurement().Match(source.Trim().ToLowerInvariant());
        return match.Success && ReadAmount(match.Groups["amount"].Value) is not null && Find(match.Groups["unit"].Value) is not null;
    }

    /// A bare measurement, as "750 m", in its kind's base unit, with its kind;
    /// null for anything else or a scale with an offset, as a temperature.
    internal static (double Base, string Kind)? Measured(string source) {
        var match = BareMeasurement().Match(source.Trim().ToLowerInvariant());
        return match.Success && ReadAmount(match.Groups["amount"].Value) is { } amount && Find(match.Groups["unit"].Value) is { Offset: 0 } unit
            ? (amount * unit.Scale, unit.Kind) : null;
    }

    [GeneratedRegex(@"^(?<amount>[-+]?\d+(?:[ .,]\d+)*)\s*(?<unit>[a-z°²0-9 ]+)$", RegexOptions.CultureInvariant)]
    private static partial Regex BareMeasurement();

    /// Whether `source` asks a conversion or names a unit, apart from the
    /// connector "in", one letter, and an everyday unit word no number counts,
    /// as "tons of tabs" or "a ton of work".
    internal static bool MentionsUnit(string source) => ReadRequest(source) is not null || UnitNames.Matches(source).Any(match =>
        match.Length > 1 && !match.Value.Equals("in", StringComparison.OrdinalIgnoreCase)
        && (Find(match.Value.ToLowerInvariant()) is not { Everyday: true } || Counted(source, match.Index)));

    private static bool Counted(string source, int unitStart) => PaletteInterpretation.NumberBefore(source, unitStart) is { } number
        && !number.Quote.Equals("a", StringComparison.OrdinalIgnoreCase) && !number.Quote.Equals("an", StringComparison.OrdinalIgnoreCase);

    // The model path reads US customary measures only; regional and metric kitchen
    // measures, which typed requests read, stay a clarification there.
    [GeneratedRegex(@"\b(?:imperial|british|uk|australian|metric\s+(?:cups?|spoons?|teaspoons?|tablespoons?|tsp|tbsp))\b",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex Regional();

    /// What `typed` asks for in the first grammar that names two known units:
    /// a question, which names the unit it asks for first, as "how many tbsp
    /// in a cup" or "tbsp in a cup", else a request, which names the
    /// measurement first, as "1 cup in tbsp".
    private static Request? ReadRequest(string typed) {
        ArgumentNullException.ThrowIfNull(typed);
        string text = typed.Trim().ToLowerInvariant();
        if (text.Length is 0 or > MaximumLength) return null;
        return Read(HowMany().Match(text), direct: false) ?? Read(Contained().Match(text), direct: false)
            ?? Read(Asking().Match(text), direct: true) ?? ReadCompound(text);
    }

    private static Request? Read(Match match, bool direct) {
        if (!match.Success || ReadAmount(match) is not { } amount || Find(match.Groups["from"].Value) is not { } named) return null;
        var into = Find(match.Groups["to"].Value) is null ? Into(match.Groups["to"].Value) : null;
        if ((into?.Major ?? Find(match.Groups["to"].Value)) is not { } asked || named == asked) return null;
        var (from, to) = Paired(named, asked) ?? (named, asked);
        if (direct && Unmeasured(match, from, to)) return null;
        // An ounce read as a fluid ounce came from a word that names no system.
        return new(amount, from, to, Into: into, GenericFrom: Generic(named, match.Groups["from"].Value) || from != named,
            GenericTo: into is null && (Generic(asked, match.Groups["to"].Value) || to != asked));
    }

    /// An offset temperature is not a unit ratio, so a request needs its actual amount.
    private static bool Unmeasured(Match match, Unit from, Unit to) =>
        !match.Groups["amount"].Success && !match.Groups["half"].Success && (from.Offset != 0 || to.Offset != 0);

    /// `unit` as it reads beside `other`: a weight ounce converted to or from
    /// a volume is the fluid ounce, as "cups to oz" and "how many ounces in a
    /// gallon" ask, unless `other` is that fluid ounce, which sets the two
    /// apart, and a stick of butter beside a weight is its 4 ounces. A weight
    /// and a volume otherwise need an ingredient.
    private static Unit Beside(Unit unit, Unit other) =>
        unit.ChoiceAlternative is { } name && Find(name) is { } alternative && alternative.Kind == other.Kind && alternative != other
            ? alternative : unit;

    /// The amount in any conversion grammar; "half" is a half, and an
    /// article, "one" or no amount means one.
    private static double? ReadAmount(Match match) =>
        match.Groups["amount"].Success ? ReadQuantity(match.Groups["amount"].Value) : match.Groups["half"].Success ? 0.5 : 1;

    /// `written` as an amount: a fraction, as "3/4" or "1 1/2", whose
    /// denominator is not zero, else what `ReadAmount` reads.
    private static double? ReadQuantity(string written) {
        var fraction = Fraction().Match(written);
        if (!fraction.Success) return ReadAmount(written);
        if (!double.TryParse(fraction.Groups["numerator"].Value, CultureInfo.InvariantCulture, out double numerator)
            || !double.TryParse(fraction.Groups["denominator"].Value, CultureInfo.InvariantCulture, out double denominator)
            || denominator == 0) return null;
        double whole = fraction.Groups["whole"].Success ? double.Parse(fraction.Groups["whole"].Value, CultureInfo.InvariantCulture) : 0;
        double value = (whole + numerator / denominator) * (fraction.Groups["sign"].Value == "-" ? -1 : 1);
        return double.IsFinite(value) ? value : null;
    }

    [GeneratedRegex(@"^(?<sign>[-+]?)(?:(?<whole>\d+)\s+)?(?<numerator>\d+)/(?<denominator>\d+)$", RegexOptions.CultureInvariant)]
    private static partial Regex Fraction();

    /// `written` as a number, or null when its separators do not read.
    /// Digits may be grouped in threes by a space or a comma, as "1,000" and
    /// "1 000", with a point before any decimals, as "1,000.5". A comma before
    /// any other run of digits, or after a lone zero, is a decimal comma, as
    /// "0,5" and "3,14"; a point is only ever the decimal point, so "1.000"
    /// is one.
    internal static double? ReadAmount(string written) {
        string sign = written.Length > 0 && written[0] is '-' or '+' ? written[..1] : "";
        string number = written[sign.Length..];
        int point = number.IndexOf('.');
        string whole = point < 0 ? number : number[..point];
        string fraction = point < 0 ? "" : number[(point + 1)..];
        if (fraction.AsSpan().IndexOfAny(" ,.") >= 0) return null;
        var groups = whole.Split(' ', ',');
        if (groups.Length > 1) {
            bool decimalComma = groups.Length == 2 && whole.Contains(',') && (groups[1].Length != 3 || groups[0] == "0");
            if (decimalComma) {
                if (fraction.Length > 0) return null;
                (whole, fraction) = (groups[0], groups[1]);
            } else if (groups[0].Length > 3 || groups.Skip(1).Any(group => group.Length != 3)) {
                return null;
            } else {
                whole = string.Concat(groups);
            }
        }
        string invariant = fraction.Length == 0 ? sign + whole : $"{sign}{whole}.{fraction}";
        return double.TryParse(invariant, NumberStyles.AllowLeadingSign | NumberStyles.AllowDecimalPoint, CultureInfo.InvariantCulture,
            out double amount) && double.IsFinite(amount) ? amount : null;
    }

    /// The unit `name` names, ignoring a leading "a" or "an" and spaces
    /// around it, or null.
    private static Unit? Find(string name) {
        string spelled = Spelled(name);
        return Units.FirstOrDefault(unit => unit.Names.Contains(spelled, StringComparer.Ordinal));
    }

    /// `name` as the catalog spells it: trimmed, without a leading "a" or
    /// "an", and without "degrees" before a one-letter scale.
    private static string Spelled(string name) {
        string trimmed = name.Trim();
        if (trimmed.StartsWith("a ", StringComparison.Ordinal)) trimmed = trimmed[2..];
        else if (trimmed.StartsWith("an ", StringComparison.Ordinal)) trimmed = trimmed[3..];
        if (trimmed.StartsWith("degrees ", StringComparison.Ordinal) && trimmed.Length <= "degrees ".Length + 1)
            trimmed = trimmed["degrees ".Length..];
        return trimmed;
    }

    private static string Named(Unit unit, double amount) => Math.Abs(amount) == 1 ? unit.One : unit.Many;

    /// `value` to about four significant digits, without trailing zeros or
    /// a negative zero.
    private static string Format(double value) {
        if (value == 0) return "0";
        double magnitude = Math.Floor(Math.Log10(Math.Abs(value)));
        int decimals = (int)Math.Clamp(3 - magnitude, 0, 6);
        double rounded = Math.Round(value, decimals, MidpointRounding.AwayFromZero);
        return rounded == 0 ? "0" : rounded.ToString("0.######", CultureInfo.InvariantCulture);
    }

    /// A request that names the measurement first: "5 km in miles", "convert
    /// 1/2 cup to ml", "what is 350 f in c" or "cup to oz", where no amount
    /// means one.
    [GeneratedRegex(@"^(?:what\s+is\s+|what['’]s\s+)?(?:convert\s+)?" + AmountSyntax + @"?(?<from>" + UnitSyntax + @")\s+(?:in|to|into|as)\s+(?<to>" + UnitSyntax + @")\s*\??$",
        RegexOptions.CultureInvariant)]
    private static partial Regex Asking();

    /// A question that names the unit it asks for first: "how many ounces in
    /// pound", "how many ounces in a pound", "how many cups are in 2 gallons",
    /// "how many ounces to a pound", "how many teaspoons make a tablespoon" or
    /// "how many cups is 16 oz".
    [GeneratedRegex(@"^how many\s+(?<to>" + UnitSyntax + @")\s+(?:(?:are\s+|is\s+)?in\s+(?:" + AmountSyntax + @"|an?\s+|one\s+)?|to\s+(?:an?|one)\s+|makes?\s+(?:up\s+)?(?:an?|one)\s+|(?:is|are)\s+(?:" + AmountSyntax + @"|an?\s+|one\s+))(?<from>" + UnitSyntax + @")\s*\??$",
        RegexOptions.CultureInvariant)]
    private static partial Regex HowMany();

    /// The same question without "how many": "tbsp in a cup", "ounces in 2
    /// cups" or "tablespoons per cup". An article, an amount or "per" before
    /// the second unit marks it, so "cup in oz" stays a request for one cup.
    [GeneratedRegex(@"^(?<to>" + UnitSyntax + @")\s+(?:(?:are\s+|is\s+)?in\s+(?:" + AmountSyntax + @"|an?\s+|one\s+)|per\s+(?:an?\s+|one\s+)?)(?<from>" + UnitSyntax + @")\s*\??$",
        RegexOptions.CultureInvariant)]
    private static partial Regex Contained();

    #endregion
}
