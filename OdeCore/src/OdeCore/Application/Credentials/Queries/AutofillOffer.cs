using OdeCore.Application;

namespace OdeCore.Contracts;

/// Whether Ode may offer address or payment card autofill for a focused field,
/// whether filling requires device owner authentication, and whether the field
/// sits in a cross-origin embedded frame.
public sealed record AutofillOffer(AutofillFormFacts Facts) : Query<AutofillOfferDecision> {
    #region Actions - Answering

    internal override AutofillOfferDecision Answer(OdeApp app) {
        return Facts.Kind.Decide(Facts);
    }

    #endregion
}
