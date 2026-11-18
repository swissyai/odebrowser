namespace OdeCore.Contracts;

/// The measurement system a person's device is set to, as Language & Region
/// offers it on the Mac and the iPhone: US customary, UK imperial or metric.
/// Measurement words that differ by system, such as cup, pint or ton, read
/// as it says. A system travels as its index in `All`, so `All` is
/// append-only.
public sealed class MeasurementSystem {
    #region Static Variables

    public static readonly MeasurementSystem US = new("us");
    public static readonly MeasurementSystem UK = new("uk");
    public static readonly MeasurementSystem Metric = new("metric");
    public static IReadOnlyList<MeasurementSystem> All { get; } = [US, UK, Metric];

    #endregion

    #region Variables

    public string Name { get; }

    #endregion

    #region Constructors

    private MeasurementSystem(string name) => Name = name;

    #endregion

    #region Actions - Lookup

    public static MeasurementSystem? Named(string? name) => All.FirstOrDefault(system => system.Name == name);

    #endregion
}
