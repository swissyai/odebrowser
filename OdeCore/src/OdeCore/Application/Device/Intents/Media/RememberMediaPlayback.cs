using OdeCore.Application;

namespace OdeCore.Contracts;

/// The page of tab `TabId` in Space `SpaceId` of workspace `WorkspaceId`, at
/// `Url`, played media for long enough to remember: `Title`, `Artist` and
/// `Album` where the page named them, whether it was a video where that is
/// known, its length and where it stood in seconds, at `PlayedAt`. The
/// history the persistent session keeps on this device holds it with the
/// address's place, while remembering what played is on, exactly where a
/// visit of that tab's page would be recorded: a tab the persistent
/// session's Space does not hold, as a Blank Window's or a private window's,
/// a locked Space or one being deleted, or an address history holds no
/// visit to keeps nothing.
public sealed record RememberMediaPlayback(Guid WorkspaceId, Guid SpaceId, Guid TabId, string Url, string? Title, string? Artist,
    string? Album, bool? IsVideo, double Duration, double Position, DateTimeOffset PlayedAt) : PaletteIntent {
    #region Actions - Device

    internal override void Apply(Device device, DeviceTurn turn) => device.RememberMedia(this);

    #endregion
}
