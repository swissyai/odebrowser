using OdeCore.Contracts;

namespace OdeCore.Domain;

/// What typed text asks the palette to work out itself, read once for each
/// query: arithmetic while the person offers the calculator, else, while
/// they offer conversions, an exact unit conversion, or the conversions a
/// partial one may be heading for, the time somewhere and a question about
/// dates. The cards show the first that answers, an outright answer keeps a
/// written answer from leading, and arithmetic is never sent away for
/// suggestions.
internal sealed record LocalAnswer(Calculation? Calculation, UnitConversion? Conversion, IReadOnlyList<UnitConversion> Choices,
    ZoneClock? Clock, bool NeedsIngredient = false, CalendarAnswer? Calendar = null) {
    #region Static Variables

    private static readonly LocalAnswer None = new(null, null, [], null);

    #endregion

    #region Variables

    /// A local card handles the text, including a required clarification;
    /// conversion choices only offer a guess. No model should answer it again.
    public bool AnswersOutright => Calculation is not null || Conversion is not null || Clock is not null || NeedsIngredient
        || Calendar is not null;

    #endregion

    #region Actions - Reading

    /// What `text`, already trimmed, asks of the palette over `context`.
    public static LocalAnswer Of(PaletteContext context, string text) {
        if (Arithmetic(context, text) is { } calculation) return new(calculation, null, [], null);
        if (!context.Preferences.Offers(PaletteSource.Conversions)) return None;
        // A last unit word that may still be another unit shows its choices,
        // even when it already names one exactly, and a word the measurement
        // setting reads otherwise than US customary shows the US reading too.
        var choices = UnitConversion.Choices(text, context.Measurement);
        if (UnitConversion.Of(text, context.Measurement) is { } conversion) return new(null, conversion, UnitConversion.Rows(conversion, choices), null);
        if (choices.Count > 0) return new(null, null, choices, ZoneClock.Of(text, context.Now, context.Zone));
        if (UnitConversion.NeedsIngredient(text)) return new(null, null, [], null, NeedsIngredient: true);
        if (CalendarAnswer.Of(text, context.Now, context.Zone) is { } calendar) return new(null, null, [], null, Calendar: calendar);
        return new(null, null, [], ZoneClock.Of(text, context.Now, context.Zone));
    }

    /// The arithmetic `text`, already trimmed, asks for while the person
    /// offers the calculator, written or asked, or null.
    public static Calculation? Arithmetic(PaletteContext context, string text) =>
        context.Preferences.Offers(PaletteSource.Calculator) ? Calculation.Asked(text) : null;

    #endregion
}
