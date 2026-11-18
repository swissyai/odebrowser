using System.Text.RegularExpressions;

namespace OdeCore.Domain;

/// What a person types to the calculator, as against the expression grammar
/// `Of` reads, which also checks a model's expressions: a question opening
/// with "what is", and words, roots and thousands separators spelled out, as
/// "1,000 * 3", "square root of 81", "5 squared" or "2 to the power of 10".
/// Spelled forms are read only here, so a model's expression can never use
/// an operation without a number the person typed for it.
public sealed partial class Calculation {
    #region Actions - Asking

    /// The calculation `typed` asks for, as it is written or asked as a
    /// question, as "what is 20% of 80?", whose expression is what follows
    /// the question's opening.
    internal static Calculation? Asked(string typed) {
        ArgumentNullException.ThrowIfNull(typed);
        string trimmed = typed.Trim();
        string expression = Question().Match(trimmed) is { Success: true } question ? question.Groups["expression"].Value : trimmed;
        return Of(expression) ?? Spelled(expression);
    }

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
