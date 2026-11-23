using OdeCore.Application;

namespace OdeCore.Contracts;

/// Chooses the engine new pages open on in `SpaceId`; null returns the Space
/// to the device's default engine. Existing pages keep their engines.
public sealed record SelectSpaceEngine(Guid SpaceId, EngineKind? Engine) : Intent {
    #region Actions - Device

    internal override IReadOnlyList<Change> Route(OdeApp app) => app.Turn(changes => {
        if (Engine is not null && app.Engines.Registered(Engine) is null) throw new Rejected(new UnregisteredEngine(Engine));
        app.Device.SelectSpaceEngine(SpaceId, Engine, changes);
    });

    #endregion
}
