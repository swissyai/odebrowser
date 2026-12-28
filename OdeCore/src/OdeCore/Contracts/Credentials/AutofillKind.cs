namespace OdeCore.Contracts;

/// What kind of autofill form a focused field belongs to, and what it requires
/// before Ode may offer or fill saved data. A kind travels as its index in
/// `All`, so `All` is append-only.
public sealed class AutofillKind {
    #region Static Variables

    /// Shipping or billing contact and postal address fields.
    public static readonly AutofillKind Address = new(
        name: "address",
        requiresDeviceAuthentication: false,
        requiresSecureContext: true);

    /// Payment card number, cardholder name, expiration and security code fields.
    /// Always requires device owner authentication and a secure context.
    public static readonly AutofillKind PaymentCard = new(
        name: "payment_card",
        requiresDeviceAuthentication: true,
        requiresSecureContext: true);

    public static IReadOnlyList<AutofillKind> All { get; } = [Address, PaymentCard];

    #endregion

    #region Variables

    public string Name { get; }

    /// Whether the person must pass Touch ID or device password before Ode
    /// reads and fills a saved entry of this kind.
    public bool RequiresDeviceAuthentication { get; }

    /// Whether both the frame and its top-level page must be secure before Ode
    /// may offer autofill for this kind.
    public bool RequiresSecureContext { get; }

    #endregion

    #region Constructors

    private AutofillKind(string name, bool requiresDeviceAuthentication, bool requiresSecureContext) {
        Name = name;
        RequiresDeviceAuthentication = requiresDeviceAuthentication;
        RequiresSecureContext = requiresSecureContext;
    }

    #endregion

    #region Actions - Lookup

    public static AutofillKind? Named(string? name) => All.FirstOrDefault(kind => kind.Name == name);

    #endregion

    #region Actions - Filling

    /// Whether an autofill prompt may be offered for `facts`, whether filling
    /// requires device authentication, and whether the focused frame belongs to
    /// a different origin than its top-level page.
    internal AutofillOfferDecision Decide(AutofillFormFacts facts) {
        ArgumentNullException.ThrowIfNull(facts);
        var frame = facts.FrameOrigin.Validated();
        var topLevel = facts.TopLevelOrigin.Validated();
        bool isCrossOriginFrame = frame != topLevel;
        bool isSecure = frame.IsSecure && topLevel.IsSecure;
        bool allowed = facts.IsTrusted && (!RequiresSecureContext || isSecure);
        return new(allowed, RequiresDeviceAuthentication, isCrossOriginFrame);
    }

    #endregion
}
