using OdeCore.Application;

namespace OdeCore.Contracts;

/// A page of Space `SpaceId` of workspace `WorkspaceId` at `Url` played media for long enough to
/// remember: `Title`, `Artist` and `Album` where the page named them,
/// whether it was a video where that is known, its length and where it
/// stood in seconds, at `PlayedAt`. The history the persistent session keeps
/// on this device holds it with the address's place, while remembering what
/// played is on; another workspace, as a private window's, a Space the
/// persistent session does not hold, or an address history holds no visit
/// to keeps nothing.
public sealed record RememberMediaPlayback(Guid WorkspaceId, Guid SpaceId, string Url, string? Title, string? Artist, string? Album, bool? IsVideo,
    double Duration, double Position, DateTimeOffset PlayedAt) : PaletteIntent {
    #region Actions - Device

    internal override void Apply(Device device, DeviceTurn turn) => device.RememberMedia(this);

    #endregion
}
