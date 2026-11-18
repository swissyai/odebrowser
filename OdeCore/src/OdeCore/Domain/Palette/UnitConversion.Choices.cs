using System.Text.RegularExpressions;

using OdeCore.Contracts;

namespace OdeCore.Domain;

internal sealed partial class UnitConversion {
    #region Static Variables

    private const int MaximumChoices = 4;

    /// The orders of magnitude within which two units are one family.
    private const double Kinship = 3;

    #endregion

    #region Actions - Choices

    /// The units the last unit word may still be, from the same catalog and
    /// amount grammar as complete conversions: after "how many oz in a", the
    /// curated units; after a prefix, as "how many oz in a ta" or "5 km in
    /// mil", every compatible unit a name of which it starts. A request that
    /// ends in a whole name of a compatible unit, as "7 km to m", is complete
    /// and answers in that unit alone, with no choices, as does a question
    /// whose number is followed by one, as "how many feet in 3 m". After "a",
    /// "an" or "one", an exact name answers alone only when no other
    /// compatible unit's name starts with it, so "how many oz in a t" offers
    /// the teaspoon, the tablespoon and both tons rather than answering for
    /// the tonne. An exact
    /// name of another kind reads as a prefix. Units of the rest of the
    /// question's family come first, so the spoons lead "how many oz in a t",
    /// then the catalog's curated order, not one inferred from usage: in a
    /// question, a whole name of two letters or more, as "ton", leads its
    /// list, while a single letter after an article is a word still being
    /// typed and comes last. Each unit reads in `system` as complete
    /// conversions do.
    public static IReadOnlyList<UnitConversion> Choices(string typed, MeasurementSystem? system = null) {
        ArgumentNullException.ThrowIfNull(typed);
        string text = typed.Trim().ToLowerInvariant();
        if (text.Length is 0 or > MaximumLength) return [];
        return QuestionChoices(text, system ?? MeasurementSystem.US) ?? RequestChoices(text, system ?? MeasurementSystem.US) ?? [];
    }

    /// The units "how many oz in a ta" may be asking about; none for "how
    /// many feet in 3 m", whose number and whole unit name complete it.
    private static IReadOnlyList<UnitConversion>? QuestionChoices(string text, MeasurementSystem system) {
        if (HowManyPrefix().Match(text) is not { Success: true } question || ReadAmount(question) is not { } amount
            || Find(question.Groups["to"].Value) is not { } to) return null;
        string prefix = question.Groups["from"].Value.Trim();
        if (question.Groups["amount"].Success && Find(prefix) is { } named && Paired(named, to) is not null) return [];
        bool namedTo = Generic(to, question.Groups["to"].Value);
        return Completions(prefix, to, prefix.Length >= 2, (unit, generic) => Paired(unit, to) is { } pair
            && ReadIn(pair, generic || pair.A != unit, namedTo || pair.B != to, system) is var (from, into)
            ? new UnitConversion(amount, from, into, pair.B.ChoiceQualifier)
            : null);
    }

    /// The units "5 km in mil" may be converting to; none for "7 km to m",
    /// which names one whole.
    private static IReadOnlyList<UnitConversion>? RequestChoices(string text, MeasurementSystem system) {
        if (RequestPrefix().Match(text) is not { Success: true } request || ReadAmount(request) is not { } given
            || Find(request.Groups["from"].Value) is not { } from || request.Groups["to"].Value.Trim() is not { Length: > 0 } target) return null;
        if (Find(target) is { } named && Paired(from, named) is not null) return [];
        bool namedFrom = Generic(from, request.Groups["from"].Value);
        return Completions(target, from, leads: true, (unit, generic) => Paired(from, unit) is { } pair
            && ReadIn(pair, namedFrom || pair.A != from, generic || pair.B != unit, system) is var (source, into)
            ? new UnitConversion(given, source, into)
            : null);
    }

    /// The conversions to every unit `prefix` may complete to that reads with
    /// `other`: first the units of `other`'s family, within a thousandfold of
    /// it, as kitchen measures are of one another and tons are not of ounces,
    /// then the rest, each group in curated order, the most common first; the
    /// exact name first when it `leads` and last when it does not; none when
    /// the exact name is the only one. A unit reached by a word that reads by
    /// the setting, or offered with no prefix, reads as the setting says.
    private static IReadOnlyList<UnitConversion> Completions(string prefix, Unit other, bool leads, Func<Unit, bool, UnitConversion?> convert) {
        var exact = Find(prefix) is { } named && Paired(named, other) is not null ? named : null;
        var units = Units.Where(unit => unit != exact && Paired(unit, other) is not null
                && (prefix.Length == 0 ? unit.ChoiceOrder > 0 : unit.Names.Any(name => name.StartsWith(prefix, StringComparison.Ordinal))))
            .OrderBy(unit => Kin(unit, other) ? 0 : 1).ThenBy(unit => unit.ChoiceOrder > 0 ? unit.ChoiceOrder : int.MaxValue).ToList();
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

    /// Whether `unit`, read beside `other`, is within a thousandfold of it:
    /// one of the measures a question about `other` most likely compares it
    /// with, as a teaspoon is of an ounce and a month of a day, while a ton is
    /// not of an ounce nor a minute of a day.
    private static bool Kin(Unit unit, Unit other) =>
        Paired(unit, other) is { } pair && Math.Abs(Math.Log10(pair.A.Scale / pair.B.Scale)) <= Kinship;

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
