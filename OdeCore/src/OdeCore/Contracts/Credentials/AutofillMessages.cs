namespace OdeCore.Contracts;

#region Queries

/// What one validated autofill focus observation says, without any address or
/// payment card material. The platform keeps all vault records; the core only
/// judges whether an offer is allowed and what authentication it requires.
public sealed record AutofillFormFacts(AutofillKind Kind, CredentialOrigin FrameOrigin,
    CredentialOrigin TopLevelOrigin, bool IsMainFrame, bool IsTrusted);

/// Whether an autofill prompt may be offered for a focused field, whether
/// filling requires Touch ID or device password, and whether the field sits in
/// a cross-origin embedded frame.
public sealed record AutofillOfferDecision(bool Allowed, bool RequiresDeviceAuthentication, bool IsCrossOriginFrame);

#endregion
