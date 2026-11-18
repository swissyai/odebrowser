using OdeCore.Contracts;
using OdeCore.Domain;

namespace OdeCore.Application;

/// What pages of the persistent session's Spaces played, which their places
/// in the history kept on this device remember while remembering what played
/// is on, and which the Command Bar offers to go back to.
internal sealed partial class Device {
    #region Static Variables

    /// The longest name of media the history keeps.
    private const int MaximumMediaText = 512;

    /// How many remembered pages, newest first, a palette reads to offer
    /// going back.
    internal const int MediaReadLimit = 500;

    #endregion

    #region Actions - Media

    /// Keeps what `played` reports, as `RememberMediaPlayback` describes: for a
    /// tab the persistent session's Space holds, or archived as it closed,
    /// since closing saves where it stopped, while that Space is neither
    /// locked nor being deleted, as a visit of the tab's page is recorded.
    internal void RememberMedia(RememberMediaPlayback played) {
        if (Persistent() is not (var workspaceId, var authority) || workspaceId != played.WorkspaceId
            || authority.History is not { } store) return;
        var preferences = PersistentPreferences() ?? authority.Current.AppPreferences ?? AppPreferences.Default;
        var session = authority.Current;
        if (!preferences.RemembersMedia || authority.IsDeleting(played.SpaceId) || Available(session, played.SpaceId) is not { } space
            || authority.IsLocked(space) || !Holds(space, played.TabId)
            || new WebAddress(played.Url).Normalized is not { } url
            || !double.IsFinite(played.Duration) || played.Duration <= 0 || !double.IsFinite(played.Position)) return;
        store.RememberMedia(session.RecordsOwner(space).Id, url, Named(played.Title), Named(played.Artist), Named(played.Album),
            played.IsVideo, played.Duration, Math.Clamp(played.Position, 0, played.Duration), played.PlayedAt);
    }

    /// What the persistent session's history remembers `space` played, last
    /// played first, or nothing for a Space outside it or while remembering
    /// what played is off. Read only when the Command Bar is asked to go back.
    internal IReadOnlyList<PlayedMedia> PlayedMedia(SpaceState space, int limit) {
        if (Persistent() is not (_, var authority) || authority.History is not { } store) return [];
        var preferences = PersistentPreferences() ?? authority.Current.AppPreferences ?? AppPreferences.Default;
        var session = authority.Current;
        if (!preferences.RemembersMedia || session.Space(space.Id) is null) return [];
        try {
            return store.PlayedMedia(session.RecordsOwner(space).Id, limit);
        } catch (Rejected) {
            return [];
        }
    }

    /// Whether `space` holds the tab `tabId`, open or archived.
    private static bool Holds(SpaceState space, Guid tabId) =>
        space.Tabs.Any(tab => tab.Id == tabId) || space.ArchivedTabs.Any(archived => archived.Tab.Id == tabId);

    private static string? Named(string? text) =>
        text?.Trim() is { Length: > 0 and <= MaximumMediaText } named ? named : null;

    #endregion
}
