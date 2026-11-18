using OdeCore.Contracts;

namespace OdeCore.Domain;

internal sealed partial class UnitConversion {
    #region Variables

    /// The same request read in US customary units, when the measurement
    /// system setting read one of its words otherwise; the card offers it as
    /// a second row.
    public UnitConversion? Other { get; private init; }

    #endregion

    #region Actions - Measurement systems

    /// `request` with each unit named by a word that reads by the setting in
    /// `system`'s unit, and the US reading as `Other` when that differs; an
    /// explicit name, as "US cup" or "imperial pint", reads as written.
    private static UnitConversion? Converted(Request request, MeasurementSystem system) {
        var read = request with {
            From = ReadIn(request.From, request.GenericFrom, system),
            To = ReadIn(request.To, request.GenericTo, system),
        };
        var us = Conversion(request, other: null);
        return read == request || us is null ? us : Conversion(read, us);
    }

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
    /// still be another unit, with the US reading right after the reading
    /// the setting gave; else that reading and the US reading; else none.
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
