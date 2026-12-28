using System.Text.Json.Nodes;

using OdeCore.Application;
using OdeCore.Contracts;
using OdeCore.Domain;

using Xunit;

namespace OdeCore.Tests;

public sealed class AutofillPolicyTests {
    #region Static Variables

    private static readonly CredentialOrigin Shop = new("https", "shop.example.com", 443);
    private static readonly CredentialOrigin PaymentFrame = new("https", "js.payments.example.com", 443);
    private static readonly CredentialOrigin Plain = new("http", "shop.example.com", 80);

    #endregion

    #region Actions - Tests

    [Fact]
    public void PaymentCardOfferRequiresTrustedEventAndSecureOriginsAndAlwaysRequiresDeviceAuthentication() {
        using var app = new OdeApp();

        var mainFrame = app.Query(new AutofillOffer(new(AutofillKind.PaymentCard, Shop, Shop, IsMainFrame: true, IsTrusted: true)));
        Assert.Equal(new AutofillOfferDecision(Allowed: true, RequiresDeviceAuthentication: true, IsCrossOriginFrame: false), mainFrame);

        var secureIframe = app.Query(new AutofillOffer(new(AutofillKind.PaymentCard, PaymentFrame, Shop, IsMainFrame: false, IsTrusted: true)));
        Assert.Equal(new AutofillOfferDecision(Allowed: true, RequiresDeviceAuthentication: true, IsCrossOriginFrame: true), secureIframe);

        var untrusted = app.Query(new AutofillOffer(new(AutofillKind.PaymentCard, Shop, Shop, IsMainFrame: true, IsTrusted: false)));
        Assert.Equal(new AutofillOfferDecision(Allowed: false, RequiresDeviceAuthentication: true, IsCrossOriginFrame: false), untrusted);

        var insecureFrame = app.Query(new AutofillOffer(new(AutofillKind.PaymentCard, Plain, Shop, IsMainFrame: false, IsTrusted: true)));
        Assert.Equal(new AutofillOfferDecision(Allowed: false, RequiresDeviceAuthentication: true, IsCrossOriginFrame: true), insecureFrame);

        var insecureTop = app.Query(new AutofillOffer(new(AutofillKind.PaymentCard, PaymentFrame, Plain, IsMainFrame: false, IsTrusted: true)));
        Assert.Equal(new AutofillOfferDecision(Allowed: false, RequiresDeviceAuthentication: true, IsCrossOriginFrame: true), insecureTop);
    }

    [Fact]
    public void AddressOfferRequiresTrustedEventAndSecureOriginsWithoutDeviceAuthentication() {
        using var app = new OdeApp();

        var mainFrame = app.Query(new AutofillOffer(new(AutofillKind.Address, Shop, Shop, IsMainFrame: true, IsTrusted: true)));
        Assert.Equal(new AutofillOfferDecision(Allowed: true, RequiresDeviceAuthentication: false, IsCrossOriginFrame: false), mainFrame);

        var untrusted = app.Query(new AutofillOffer(new(AutofillKind.Address, Shop, Shop, IsMainFrame: true, IsTrusted: false)));
        Assert.Equal(new AutofillOfferDecision(Allowed: false, RequiresDeviceAuthentication: false, IsCrossOriginFrame: false), untrusted);

        var insecure = app.Query(new AutofillOffer(new(AutofillKind.Address, Plain, Plain, IsMainFrame: true, IsTrusted: true)));
        Assert.Equal(new AutofillOfferDecision(Allowed: false, RequiresDeviceAuthentication: false, IsCrossOriginFrame: false), insecure);
    }

    [Fact]
    public void InvalidOriginsAreRejected() {
        using var app = new OdeApp();
        var invalid = new CredentialOrigin("javascript", "shop.example.com", 443);

        var refusal = Assert.Throws<Rejected>(() =>
            app.Query(new AutofillOffer(new(AutofillKind.PaymentCard, invalid, Shop, IsMainFrame: true, IsTrusted: true)))).Rejection;
        Assert.Equal(new InvalidCredentialOrigin(), refusal);
    }

    [Fact]
    public void OlderStoredCredentialPreferencesDecodeMissingAutofillFlagsToDefaults() {
        var legacy = new JsonObject {
            ["isEnabled"] = true,
            ["syncsCrestPasswordsWithICloud"] = false,
            ["alsoOffersSaveToSystemPasswords"] = true
        };

        var decoded = StoredSessionCodec.DecodeCredentialPreferences(legacy);
        Assert.Equal(new CredentialPreferences(true, false, true, AutofillsAddresses: true, AutofillsPaymentCards: true), decoded);

        var updated = decoded with { AutofillsAddresses = false, AutofillsPaymentCards = false };
        Assert.Equal(updated, StoredSessionCodec.DecodeCredentialPreferences(StoredSessionCodec.Encode(updated)));
    }

    [Fact]
    public void AutofillPreferencesPropagateAcrossSubSpaceGroups() {
        var primary = SpaceTemplate.Ordinary.Make(Guid.NewGuid(), Guid.NewGuid(), Guid.NewGuid, 1, DateTimeOffset.UnixEpoch);
        var child = SpaceTemplate.Ordinary.Make(Guid.NewGuid(), primary.ProfileId, Guid.NewGuid, 2, DateTimeOffset.UnixEpoch);
        var updatedPrimary = primary.Configured(primary.Settings with {
            CredentialPreferences = primary.Settings.CredentialPreferences with {
                AutofillsAddresses = false,
                AutofillsPaymentCards = false
            }
        });

        var settled = GroupSetting.Settled([updatedPrimary, child]);
        Assert.False(settled[1].Settings.CredentialPreferences.AutofillsAddresses);
        Assert.False(settled[1].Settings.CredentialPreferences.AutofillsPaymentCards);
    }

    #endregion
}
