using OdeCore.Contracts;

namespace OdeCore.Domain;

internal sealed partial class UnitConversion {
    #region Variables

    /// The same request read the other way, when the measurement system
    /// setting read one of its words otherwise than US customary: the US
    /// reading after the setting's, or the setting's after the US reading
    /// when that leads. The card offers it as a second row.
    public UnitConversion? Other { get; private init; }

    #endregion

    #region Actions - Measurement systems

    /// `request` with each unit named by a word that reads by the setting in
    /// `system`'s unit, and the US reading as `Other` when that differs; an
    /// explicit name, as "US cup" or "imperial pint", reads as written. When
    /// the setting's reading would set measures of two standards against each
    /// other and the US reading would not, the US reading leads and the
    /// setting's comes second: a US stick of butter in metric tablespoons, or
    /// a metric cup in imperial fluid ounces, is a figure no recipe uses.
    private static UnitConversion? Converted(Request request, MeasurementSystem system) {
        var read = request with {
            From = ReadIn(request.From, request.GenericFrom, system),
            To = ReadIn(request.To, request.GenericTo, system),
        };
        var us = Conversion(request, other: null);
        if (read == request || us is null) return us;
        return SettingLeads((read.From, read.To), (request.From, request.To))
            ? Conversion(read, us)
            : Conversion(request, Conversion(read, other: null));
    }

    /// `pair` read in `system` where a word that reads by the setting named
    /// each unit, unless that sets two standards against each other and
    /// `pair` as written does not; then `pair` as written.
    private static (Unit A, Unit B) ReadIn((Unit A, Unit B) pair, bool genericA, bool genericB, MeasurementSystem system) {
        (Unit A, Unit B) read = (ReadIn(pair.A, genericA, system), ReadIn(pair.B, genericB, system));
        return SettingLeads(read, pair) ? read : pair;
    }

    /// Whether the setting's reading of a pair leads its US reading: unless
    /// it sets measures of two standards against each other and the US
    /// reading does not.
    private static bool SettingLeads((Unit A, Unit B) read, (Unit A, Unit B) us) => OneStandard(read) || !OneStandard(us);

    /// Whether `pair` holds measures of at most one standard; units every
    /// system shares fit any.
    private static bool OneStandard((Unit A, Unit B) pair) =>
        pair.A.DefinedBy is not { } first || pair.B.DefinedBy is not { } second || first == second;

    private static UnitConversion? Conversion(Request request, UnitConversion? other) {
        var conversion = new UnitConversion(request.Amount, request.From, request.To, asked: request.Asked, into: request.Into) { Other = other };
        return double.IsFinite(conversion.Value) && (request.Into is null || conversion.Value >= 0) ? conversion : null;
    }

    /// `unit` as `system` reads it when a word that reads by the setting named it.
    private static Unit ReadIn(Unit unit, bool generic, MeasurementSystem system) =>
        generic && unit.Setting is { } setting && setting.Units.TryGetValue(system, out var name) && Find(name) is { } reading ? reading : unit;

    /// Whether `typed` names `unit` by a word that reads by the setting.
    private static bool Generic(Unit unit, string typed) => unit.Setting is { } setting && setting.Names.Contains(Spelled(typed));

    private static Reading Reads(string[] names, string uk, string metric) =>
        new(names, new Dictionary<MeasurementSystem, string> { [MeasurementSystem.UK] = uk, [MeasurementSystem.Metric] = metric });

    /// The rows a conversion shows: its choices when the last unit word may
    /// still be another unit, with its other reading right after the reading
    /// that leads; else that reading and the other; else none.
    internal static IReadOnlyList<UnitConversion> Rows(UnitConversion conversion, IReadOnlyList<UnitConversion> choices) {
        if (conversion.Other is not { } other) return choices;
        if (choices.Count == 0) return [conversion, other];
        int at = choices.ToList().FindIndex(choice => choice.from == conversion.from && choice.to == conversion.to);
        List<UnitConversion> rows = at < 0 ? [conversion, .. choices] : [.. choices];
        rows.Insert(Math.Max(at, 0) + 1, other);
        return [.. rows.Take(MaximumChoices)];
    }

    #endregion
}
