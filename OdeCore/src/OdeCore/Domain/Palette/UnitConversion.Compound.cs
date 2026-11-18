using System.Globalization;
using System.Text.RegularExpressions;

namespace OdeCore.Domain;

internal sealed partial class UnitConversion {
    #region Actions - Compound measures

    /// An amount given in both units of a pair, as "5 ft 10 in to cm", "5'10
    /// in cm", "6′2″ to m" or "5 lb 3 oz in kg", in the smaller unit. A foot
    /// mark alone before a number implies inches after it.
    private static Request? ReadCompound(string text) {
        var match = Compound().Match(text);
        if (!match.Success || Find(Marked(match.Groups["major"].Value)) is not { } major) return null;
        var minor = match.Groups["minor"].Success ? Find(Marked(match.Groups["minor"].Value)) : major == Find("foot") ? Find("inch") : null;
        if (Pairs.FirstOrDefault(pair => pair.Major == major && pair.Minor == minor) is not { } given) return null;
        double majorCount = double.Parse(match.Groups["majorCount"].Value, CultureInfo.InvariantCulture);
        double minorCount = double.Parse(match.Groups["minorCount"].Value, CultureInfo.InvariantCulture);
        var into = Find(match.Groups["to"].Value) is null ? Into(match.Groups["to"].Value) : null;
        if ((into?.Major ?? Find(match.Groups["to"].Value)) is not { } to) return null;
        string asked = $"{Format(majorCount)} {Named(given.Major, majorCount)} {Format(minorCount)} {Named(given.Minor, minorCount)}";
        return new(majorCount * Ratio(given) + minorCount, given.Minor, to, asked, into);
    }

    /// The pair `typed` asks the answer in, as "feet and inches" or "lbs and oz".
    private static Pair? Into(string typed) {
        var match = PairNames().Match(typed.Trim());
        return match.Success && Find(match.Groups["major"].Value) is { } major && Find(match.Groups["minor"].Value) is { } minor
            ? Pairs.FirstOrDefault(pair => pair.Major == major && pair.Minor == minor) : null;
    }

    /// `Value`, in the pair's larger unit, written in both: whole larger units,
    /// then the rest in the smaller one to about four significant digits, as
    /// "5 feet 10.08 inches"; a rest that rounds to a whole larger unit carries.
    private string Split(Pair pair) {
        double ratio = Ratio(pair);
        double whole = Math.Floor(Value);
        string rest = Format((Value - whole) * ratio);
        if (double.Parse(rest, CultureInfo.InvariantCulture) >= ratio) (whole, rest) = (whole + 1, "0");
        string major = $"{Format(whole)} {Named(pair.Major, whole)}";
        return rest == "0" ? major : $"{major} {rest} {Named(pair.Minor, double.Parse(rest, CultureInfo.InvariantCulture))}";
    }

    private static Pair Paired(string major, string minor) => new(Find(major)!, Find(minor)!);

    /// How many of the smaller unit make one of the larger, a whole number.
    private static double Ratio(Pair pair) => Math.Round(pair.Major.Scale / pair.Minor.Scale);

    /// A typographic foot or inch mark as the catalog spells it.
    private static string Marked(string name) => name switch {
        "’" or "′" => "'",
        "”" or "″" or "''" or "’’" => "\"",
        _ => name,
    };

    [GeneratedRegex(@"^(?:what\s+is\s+|what['’]s\s+|convert\s+)?(?<majorCount>\d+(?:\.\d+)?)\s*(?<major>[a-z]+|['’′])\s*(?:and\s+)?(?<minorCount>\d+(?:\.\d+)?)\s*(?<minor>[a-z]+|[""”″]|''|’’)?\s+(?:in|to|into|as)\s+(?<to>[a-z°""'/²0-9 &]+?)\s*\??$",
        RegexOptions.CultureInvariant)]
    private static partial Regex Compound();

    [GeneratedRegex(@"^(?<major>[a-z]+)\s+(?:(?:and|&)\s+)?(?<minor>[a-z]+)$", RegexOptions.CultureInvariant)]
    private static partial Regex PairNames();

    #endregion
}
