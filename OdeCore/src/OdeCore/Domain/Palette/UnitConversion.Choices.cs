using System.Text.RegularExpressions;

using OdeCore.Contracts;

namespace OdeCore.Domain;

internal sealed partial class UnitConversion {
    #region Static Variables

    private const int MaximumChoices = 4;

    #endregion

    #region Actions - Choices

    /// The units the last unit word may still be, from the same catalog and
    /// amount grammar as complete conversions: after "how many oz in a", the
    /// curated units; after a prefix, as "how many oz in a ta" or "5 km in
    /// mi", every compatible unit a name of which it starts. An exact name
    /// answers alone, with no choices, only when no other compatible unit's
    /// name starts with it, so "how many oz in a t" offers the teaspoon, the
    /// tablespoon and both tons rather than answering for the tonne. An exact
    /// name of another kind reads as a prefix. The catalog's order is curated,
    /// not inferred from usage: a symbol at a request's end, as "10 ft in m",
    /// and a whole name of two letters or more, as "ton", lead their list,
    /// while a single letter after an article is a word still being typed and
    /// comes last. Each unit reads in `system` as complete conversions do.
    public static IReadOnlyList<UnitConversion> Choices(string typed, MeasurementSystem? system = null) {
        ArgumentNullException.ThrowIfNull(typed);
        string text = typed.Trim().ToLowerInvariant();
        var setting = system ?? MeasurementSystem.US;
        if (text.Length is 0 or > MaximumLength) return [];
        if (HowManyPrefix().Match(text) is { Success: true } question && ReadAmount(question) is { } amount
            && Find(question.Groups["to"].Value) is { } to) {
            string prefix = question.Groups["from"].Value.Trim();
            bool namedTo = Generic(to, question.Groups["to"].Value);
            return Completions(prefix, to, prefix.Length >= 2, (unit, generic) => Paired(unit, to) is { } pair
                ? new UnitConversion(amount, ReadIn(pair.A, generic || pair.A != unit, setting), ReadIn(pair.B, namedTo || pair.B != to, setting),
                    pair.B.ChoiceQualifier)
                : null);
        }
        if (RequestPrefix().Match(text) is { Success: true } request && ReadAmount(request) is { } given
            && Find(request.Groups["from"].Value) is { } from && request.Groups["to"].Value.Trim() is { Length: > 0 } target) {
            bool namedFrom = Generic(from, request.Groups["from"].Value);
            return Completions(target, from, leads: true, (unit, generic) => Paired(from, unit) is { } pair
                ? new UnitConversion(given, ReadIn(pair.A, namedFrom || pair.A != from, setting), ReadIn(pair.B, generic || pair.B != unit, setting))
                : null);
        }
        return [];
    }

    /// The conversions to every unit `prefix` may complete to that reads with
    /// `other`, in curated order, the exact name first when it `leads` and
    /// last when it does not; none when the exact name is the only one. A
    /// unit reached by a word that reads by the setting, or offered with no
    /// prefix, reads as the setting says.
    private static IReadOnlyList<UnitConversion> Completions(string prefix, Unit other, bool leads, Func<Unit, bool, UnitConversion?> convert) {
        var exact = Find(prefix) is { } named && Paired(named, other) is not null ? named : null;
        var units = Units.Where(unit => unit != exact && Paired(unit, other) is not null
                && (prefix.Length == 0 ? unit.ChoiceOrder > 0 : unit.Names.Any(name => name.StartsWith(prefix, StringComparison.Ordinal))))
            .OrderBy(unit => unit.ChoiceOrder > 0 ? unit.ChoiceOrder : int.MaxValue).ToList();
        if (exact is not null) {
            if (units.Count == 0) return [];
            units.Insert(leads ? 0 : units.Count, exact);
        }
        bool Generic(Unit unit) => prefix.Length == 0 || unit.Setting is { } setting
            && setting.Names.Any(name => name.StartsWith(prefix, StringComparison.Ordinal));
        // A unit and its reading of the other kind, as a stick of butter and its weight, show once.
        return [.. units.Select(unit => convert(unit, Generic(unit))).OfType<UnitConversion>().Where(conversion => double.IsFinite(conversion.Value))
            .DistinctBy(conversion => (conversion.from, conversion.to)).Take(MaximumChoices)];
    }

    /// `a` and `b` as they read beside each other: as typed when they share a
    /// kind, else `a` in its reading of `b`'s kind, else `b` in its reading
    /// of `a`'s kind; null when they share none or are one unit.
    private static (Unit A, Unit B)? Paired(Unit a, Unit b) {
        (Unit A, Unit B)? pair = a.Kind == b.Kind ? (a, b) : Beside(a, b).Kind == b.Kind ? (Beside(a, b), b)
            : Beside(b, a).Kind == a.Kind ? (a, Beside(b, a)) : null;
        return pair is { } read && read.A != read.B ? read : null;
    }

    [GeneratedRegex(@"^how many\s+(?<to>[a-z°""'/²0-9 ]+?)\s+(?:are\s+|is\s+)?in\s+(?:(?<amount>[-+]?\d+(?:[.,]\d+)?)\s*|an?\b\s*|one\b\s*)(?<from>[a-z°""'/²0-9 ]*)$",
        RegexOptions.CultureInvariant)]
    private static partial Regex HowManyPrefix();

    /// A request whose last unit is still being typed, as "5 km in mi".
    [GeneratedRegex(@"^(?:what\s+is\s+|what['’]s\s+)?(?:convert\s+)?" + AmountSyntax + @"?(?<from>" + UnitSyntax + @")\s+(?:in|to|into|as)\s+(?<to>[a-z°/² ]*)$",
        RegexOptions.CultureInvariant)]
    private static partial Regex RequestPrefix();

    #endregion
}
