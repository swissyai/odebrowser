using OdeCore.Contracts;

namespace OdeCore.Application;

/// A video service whose player plays only in an engine with the platform's
/// protected media. Ode's Chromium does not include Widevine, so these sites
/// open in an engine with platform protected media unless the person chose
/// an engine for the site. Playback still depends on the site's support.
internal sealed class ProtectedMediaService {
    #region Static Variables

    public static readonly ProtectedMediaService Netflix = new("netflix.com");
    public static readonly ProtectedMediaService DisneyPlus = new("disneyplus.com");
    public static readonly ProtectedMediaService Max = new("max.com", "hbomax.com");
    public static readonly ProtectedMediaService PrimeVideo = new("primevideo.com");

    public static IReadOnlyList<ProtectedMediaService> All { get; } = [Netflix, DisneyPlus, Max, PrimeVideo];

    #endregion

    #region Variables

    /// The canonical root domains the service's site, sign-in, and player load from.
    private readonly IReadOnlyList<string> domains;

    #endregion

    #region Constructors

    private ProtectedMediaService(params string[] domains) =>
        this.domains = [.. domains.Select(domain => domain.ToLowerInvariant())];

    #endregion

    #region Actions - Lookup

    /// The service `origin` belongs to, or null for any other site.
    public static ProtectedMediaService? Serving(SiteOrigin origin) =>
        origin.Scheme == WebScheme.Https.Name && origin.Port == WebScheme.Https.DefaultPort
            ? All.FirstOrDefault(service => service.Matches(origin.Host))
            : null;

    /// Whether `host` is one of this service's root domains or a subdomain under it.
    private bool Matches(string host) => domains.Any(domain =>
        string.Equals(host, domain, StringComparison.Ordinal)
        || (host.Length > domain.Length + 1
            && host[host.Length - domain.Length - 1] == '.'
            && host.EndsWith(domain, StringComparison.Ordinal)));

    #endregion
}
