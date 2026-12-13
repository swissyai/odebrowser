using OdeCore.Contracts;

namespace OdeCore.Domain;

/// Strips known tracking query parameters from an HTTP or HTTPS web address
/// while keeping functional query parameters, encoding, and fragments intact.
public sealed class CleanLink {
    #region Static Variables

    private static readonly HashSet<string> TrackingParameters = new(StringComparer.Ordinal) {
        "fbclid", "gclid", "dclid", "msclkid", "yclid",
        "mc_cid", "mc_eid", "si", "igsh", "igshid",
        "ref_src", "ref_url", "_hsenc", "_hsmi", "mkt_tok", "s_cid"
    };

    private static readonly HashSet<string> AmazonTrackingParameters = new(StringComparer.Ordinal) {
        "qid", "sr", "ref_"
    };

    private static readonly HashSet<string> SingleLabelAmazonTlds = new(StringComparer.Ordinal) {
        "ae", "ca", "cn", "com", "de", "eg", "es", "fr", "ie", "in", "it", "nl", "pl", "sa", "se", "sg"
    };

    private static readonly HashSet<string> TwoLabelAmazonTlds = new(StringComparer.Ordinal) {
        "co.jp", "co.uk", "co.za", "com.au", "com.be", "com.br", "com.mx", "com.tr"
    };

    #endregion

    #region Variables

    public string Url { get; }
    public int RemovedParameterCount { get; }
    public bool WasCleaned => RemovedParameterCount > 0;

    #endregion

    #region Constructors

    private CleanLink(string url, int removedParameterCount) {
        Url = url;
        RemovedParameterCount = removedParameterCount;
    }

    #endregion

    #region Actions - Cleaning

    /// Returns `url` with tracking parameters stripped, or unchanged when it is
    /// not an HTTP/HTTPS web link or carries no tracking parameters.
    public static CleanLink Of(string url) {
        ArgumentNullException.ThrowIfNull(url);
        if (!Uri.TryCreate(url, UriKind.Absolute, out var uri) || WebScheme.Spelled(uri.Scheme) is null) {
            return new CleanLink(url, 0);
        }

        int fragmentIndex = url.IndexOf('#');
        string withoutFragment = fragmentIndex >= 0 ? url[..fragmentIndex] : url;
        string fragment = fragmentIndex >= 0 ? url[fragmentIndex..] : "";
        int queryIndex = withoutFragment.IndexOf('?');
        if (queryIndex < 0) return new CleanLink(url, 0);

        string basePart = withoutFragment[..queryIndex];
        string queryPart = withoutFragment[(queryIndex + 1)..];
        if (queryPart.Length == 0) return new CleanLink(url, 0);

        bool isAmazonHost = IsAmazonHost(uri.IdnHost);
        var (kept, removedCount) = FilterQueryParts(queryPart, isAmazonHost);
        if (removedCount == 0) return new CleanLink(url, 0);
        if (kept.Count == 0) return new CleanLink(basePart + fragment, removedCount);
        return new CleanLink($"{basePart}?{string.Join('&', kept)}{fragment}", removedCount);
    }

    private static (List<string> Kept, int RemovedCount) FilterQueryParts(string queryPart, bool isAmazonHost) {
        List<string> kept = [];
        int removedCount = 0;
        foreach (string part in queryPart.Split('&')) {
            if (part.Length == 0) continue;
            string key = NormalizedParameterKey(part);
            if (IsTrackingParameter(key, isAmazonHost)) {
                removedCount++;
            } else {
                kept.Add(part);
            }
        }
        return (kept, removedCount);
    }

    private static string NormalizedParameterKey(string part) {
        int equalsIndex = part.IndexOf('=');
        string rawKey = equalsIndex >= 0 ? part[..equalsIndex] : part;
        try {
            return Uri.UnescapeDataString(rawKey).ToLowerInvariant();
        } catch (UriFormatException) {
            return rawKey.ToLowerInvariant();
        }
    }

    private static bool IsTrackingParameter(string key, bool isAmazonHost) {
        if (key.Length == 0) return false;
        if (key.StartsWith("utm_", StringComparison.Ordinal) || TrackingParameters.Contains(key)) return true;
        if (!isAmazonHost) return false;
        return AmazonTrackingParameters.Contains(key)
            || key.StartsWith("pd_rd_", StringComparison.Ordinal)
            || key.StartsWith("pf_rd_", StringComparison.Ordinal);
    }

    private static bool IsAmazonHost(string host) {
        if (string.IsNullOrEmpty(host)) return false;
        string[] labels = host.TrimEnd('.').ToLowerInvariant().Split('.', StringSplitOptions.RemoveEmptyEntries);
        if (labels.Length >= 2 && labels[^2] == "amazon" && SingleLabelAmazonTlds.Contains(labels[^1])) return true;
        return labels.Length >= 3 && labels[^3] == "amazon" && TwoLabelAmazonTlds.Contains($"{labels[^2]}.{labels[^1]}");
    }

    #endregion
}
