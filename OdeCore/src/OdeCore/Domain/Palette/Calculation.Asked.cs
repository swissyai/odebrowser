using System.Globalization;
using System.Text.RegularExpressions;

namespace OdeCore.Domain;

/// What a person types to the calculator, as against the expression grammar
/// `Of` reads, which also checks a model's expressions: a question opening
/// with "what is", and words, roots and thousands separators spelled out, as
/// "1,000 * 3", "square root of 81", "5 squared" or "2 to the power of 10",
/// and percentages asked the way calculators read them, as "80 + 15%" or "20
/// is what percent of 80". These forms are read only here, so a model's
/// expression can never use an operation without a number the person typed
/// for it.
public sealed partial class Calculation {
    #region Actions - Asking

    /// The calculation `typed` asks for, as it is written or asked as a
    /// question, as "what is 20% of 80?", whose expression is what follows
    /// the question's opening.
    internal static Calculation? Asked(string typed) {
        ArgumentNullException.ThrowIfNull(typed);
        string trimmed = typed.Trim();
        string expression = Question().Match(trimmed) is { Success: true } question ? question.Groups["expression"].Value : trimmed;
        return Of(expression) ?? Spelled(expression) ?? Proportion(expression);
    }

    /// A percentage asked the way calculators read it, shown as typed: "80 +
    /// 15%" adds 15% of 80, as Apple's and Google's calculators do; "15% tip
    /// on 80" is the tip, shown with its total; "20 is what percent of 80" and
    /// "what percent is 20 of 80" are a share; "50 is 20% of what" is the
    /// whole; "percentage change from 80 to 100" is a change; and "15%
    /// decrease from 813" applies one.
    private static Calculation? Proportion(string expression) {
        string shown = expression.TrimEnd('?').TrimEnd();
        string text = Thousands().Replace(shown, "");
        return Added(text, shown) ?? Tip(text, shown) ?? Share(text, shown) ?? Whole(text, shown) ?? Change(text, shown)
            ?? Adjusted(text, shown) ?? Measures(text, shown) ?? Fraction(text, shown);
    }

    private static Calculation? Added(string text, string shown) {
        var match = AddedPercent().Match(text);
        if (!match.Success || Amount(match.Groups["base"].Value) is not { } amount || Plain(match.Groups["rate"].Value) is not { } rate)
            return null;
        double portion = amount * rate / 100;
        return Result(shown, match.Groups["sign"].Value == "+" ? amount + portion : amount - portion);
    }

    private static Calculation? Tip(string text, string shown) {
        var match = TipOn().Match(text);
        if (!match.Success || Plain(match.Groups["rate"].Value) is not { } rate || Plain(match.Groups["amount"].Value) is not { } amount)
            return null;
        double tip = amount * rate / 100;
        string currency = match.Groups["currency"].Value;
        return Result(shown, tip, $"{currency}{Written(tip)} tip, {currency}{Written(amount + tip)} total");
    }

    private static Calculation? Share(string text, string shown) {
        var match = ShareOf().Match(text);
        // Without a whole, only a fraction or decimal is a share, as "1/8 is what %";
        // "20 is what percent" is still being typed.
        if (!match.Success || !match.Groups["whole"].Success && !match.Groups["part"].Value.Any(character => character is '/' or '.')
            || Amount(match.Groups["part"].Value) is not { } part) return null;
        double? whole = match.Groups["whole"].Success ? Amount(match.Groups["whole"].Value) : 1;
        return whole is { } of && of != 0 ? Result(shown, part / of * 100, percentage: true) : null;
    }

    private static Calculation? Whole(string text, string shown) {
        var match = WholeOf().Match(text);
        if (!match.Success || Plain(match.Groups["part"].Value) is not { } part || Plain(match.Groups["rate"].Value) is not { } rate
            || rate == 0) return null;
        return Result(shown, part / (rate / 100));
    }

    /// The change from one amount to another as a share of the first; a
    /// decrease is written as a positive share.
    private static Calculation? Change(string text, string shown) {
        var match = ChangeFrom().Match(text);
        if (!match.Success || Plain(match.Groups["from"].Value) is not { } from || Plain(match.Groups["to"].Value) is not { } to
            || from == 0) return null;
        double change = (to - from) / from * 100;
        return Result(shown, match.Groups["kind"].Value.Equals("decrease", StringComparison.OrdinalIgnoreCase) ? -change : change,
            percentage: true);
    }

    private static Calculation? Adjusted(string text, string shown) {
        var match = AdjustedBy().Match(text);
        if (!match.Success || Plain(match.Groups["rate"].Value) is not { } rate || Plain(match.Groups["amount"].Value) is not { } amount)
            return null;
        bool less = match.Groups["kind"].Value.ToLowerInvariant() is "decrease" or "less";
        return Result(shown, amount * (1 + (less ? -rate : rate) / 100));
    }

    /// "750 m as % of 3 km": a share of two measurements of one kind.
    private static Calculation? Measures(string text, string shown) {
        var match = AsShareOf().Match(text);
        if (!match.Success || UnitConversion.Measured(match.Groups["part"].Value) is not { } part
            || UnitConversion.Measured(match.Groups["whole"].Value) is not { } whole || part.Kind != whole.Kind || whole.Base == 0) return null;
        return Result(shown, part.Base / whole.Base * 100, percentage: true);
    }

    /// "1.75 as fraction": a decimal written exactly as a reduced fraction,
    /// and as a whole number with one when it is larger than one.
    private static Calculation? Fraction(string text, string shown) {
        var match = AsFraction().Match(text);
        if (!match.Success || Plain(match.Groups["number"].Value) is not { } value) return null;
        string digits = match.Groups["decimals"].Value;
        long denominator = (long)Math.Pow(10, digits.Length);
        long numerator = (long)Math.Round(Math.Abs(value) * denominator);
        long divisor = Divisor(numerator, denominator);
        (numerator, denominator) = (numerator / divisor, denominator / divisor);
        string sign = value < 0 ? "-" : "";
        string exact = denominator == 1 ? $"{sign}{numerator}" : $"{sign}{numerator}/{denominator}";
        string? mixed = denominator > 1 && numerator > denominator
            ? $"{sign}{numerator / denominator} {numerator % denominator}/{denominator}" : null;
        return new Calculation(shown) { Value = value == 0 ? 0 : value, Line = mixed is null ? exact : $"{exact} = {mixed}", Exact = exact };
    }

    private static long Divisor(long first, long second) => second == 0 ? first : Divisor(second, first % second);

    private static Calculation? Result(string shown, double value, string? line = null, bool percentage = false) =>
        double.IsFinite(value) ? new Calculation(shown) { Value = value == 0 ? 0 : value, Line = line, IsPercentage = percentage } : null;

    /// A number, or the value of an expression the calculator reads.
    private static double? Amount(string text) => Plain(text) ?? Of(text)?.Value;

    private static double? Plain(string text) =>
        double.TryParse(text.Trim(), NumberStyles.AllowLeadingSign | NumberStyles.AllowDecimalPoint, CultureInfo.InvariantCulture,
            out double value) && double.IsFinite(value) ? value : null;

    private static string Written(double value) => value.ToString("G12", CultureInfo.InvariantCulture);

    [GeneratedRegex(@"^(?<base>.+?)\s*(?<sign>[+\-−])\s*(?<rate>\d+(?:\.\d+)?)\s*%$", RegexOptions.CultureInvariant)]
    private static partial Regex AddedPercent();

    [GeneratedRegex(@"^(?<rate>\d+(?:\.\d+)?)\s*(?:%|percent)\s+tip\s+(?:on|for|of)\s+(?<currency>[$€£]?)(?<amount>\d+(?:\.\d+)?)$",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex TipOn();

    [GeneratedRegex(@"^(?:what\s+(?:%|percent(?:age)?)\s+is\s+(?<part>.+?)\s+of\s+(?<whole>.+?)|(?<part>.+?)\s+is\s+what\s+(?:%|percent(?:age)?)(?:\s+of\s+(?<whole>.+?))?|what\s+(?:%|percent(?:age)?)\s+of\s+(?<whole>.+?)\s+is\s+(?<part>.+?))$",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex ShareOf();

    [GeneratedRegex(@"^(?:(?<part>-?\d+(?:\.\d+)?)\s+is\s+(?<rate>-?\d+(?:\.\d+)?)\s*(?:%|percent)\s+of\s+what|(?<rate>-?\d+(?:\.\d+)?)\s*(?:%|percent)\s+of\s+what\s+is\s+(?<part>-?\d+(?:\.\d+)?))$",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex WholeOf();

    [GeneratedRegex(@"^(?:the\s+)?(?:%|percent(?:age)?)\s+(?<kind>change|increase|decrease|difference)\s+(?:from\s+)?(?<from>-?\d+(?:\.\d+)?)\s+to\s+(?<to>-?\d+(?:\.\d+)?)$",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex ChangeFrom();

    [GeneratedRegex(@"^(?<rate>\d+(?:\.\d+)?)\s*(?:%|percent)\s+(?<kind>increase|decrease|more|less)\s+(?:on|from|of|than)\s+(?<amount>-?\d+(?:\.\d+)?)$",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex AdjustedBy();

    [GeneratedRegex(@"^(?<part>.+?)\s+(?:as\s+(?:a\s+)?(?:%|percent(?:age)?)\s+of|is\s+what\s+(?:%|percent(?:age)?)\s+of)\s+(?<whole>.+)$",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex AsShareOf();

    [GeneratedRegex(@"^(?<number>-?\d{1,9}(?:\.(?<decimals>\d{1,9}))?)\s+(?:as|in|to)\s+(?:a\s+)?fraction$",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex AsFraction();

    /// `expression` with its spelled operations written as the calculator's
    /// symbols and worked out, shown as typed; null when nothing was spelled
    /// or the symbols do not read.
    private static Calculation? Spelled(string expression) {
        string symbols = Thousands().Replace(expression, "");
        symbols = SquareRoot().Replace(symbols, root => $"({root.Groups["operand"].Value}^0.5)");
        symbols = CubeRoot().Replace(symbols, root => $"({root.Groups["operand"].Value}^(1/3))");
        symbols = Squared().Replace(symbols, "^2");
        symbols = Cubed().Replace(symbols, "^3");
        symbols = Times().Replace(symbols, " * ");
        symbols = PowerOf().Replace(symbols, "^");
        return symbols != expression && Of(symbols) is { } spelled ? new Calculation(expression) { Value = spelled.Value } : null;
    }

    [GeneratedRegex(@"^(?:what\s+is|what['’]s)\s+(?<expression>.+?)\s*\??$", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex Question();

    /// A comma between digit groups of three, as in "1,000": a decimal comma
    /// before any other run of digits stays and does not read.
    [GeneratedRegex(@"(?<=\d),(?=\d{3}(?!\d))", RegexOptions.CultureInvariant)]
    private static partial Regex Thousands();

    [GeneratedRegex(@"(?:\b(?:square\s+root\s+of|sqrt)|√)\s*(?<operand>\d+(?:\.\d+)?|\([^()]*\))", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex SquareRoot();

    [GeneratedRegex(@"(?:\bcube\s+root\s+of|∛)\s*(?<operand>\d+(?:\.\d+)?|\([^()]*\))", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex CubeRoot();

    [GeneratedRegex(@"(?<=[\d)])\s*\bsquared\b", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex Squared();

    [GeneratedRegex(@"(?<=[\d)])\s*\bcubed\b", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex Cubed();

    [GeneratedRegex(@"(?<=[\d)])\s+times\s+(?=[-+(\d])", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex Times();

    [GeneratedRegex(@"(?<=[\d)])\s+(?:to\s+the\s+power\s+of|power)\s+(?=[-+(\d])", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex PowerOf();

    #endregion
}
