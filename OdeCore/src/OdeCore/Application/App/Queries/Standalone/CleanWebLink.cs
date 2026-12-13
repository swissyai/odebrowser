using OdeCore.Application;
using OdeCore.Domain;

namespace OdeCore.Contracts;

/// Strips tracking query parameters from `Url` by the core's one rule
/// (`CleanLink.Of`). Reads no state, so platforms can clean links anywhere.
public sealed record CleanWebLink(string Url) : StandaloneQuery<CleanedLink> {
    #region Actions - Answering

    internal override CleanedLink Answer(StandaloneContext context) {
        var cleaned = CleanLink.Of(Url);
        return new(cleaned.Url, cleaned.RemovedParameterCount);
    }

    #endregion
}
