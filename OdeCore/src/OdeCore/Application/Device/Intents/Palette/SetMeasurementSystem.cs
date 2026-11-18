using OdeCore.Application;

namespace OdeCore.Contracts;

/// Has the device read measurement words in `System`, the measurement system
/// the platform's Language & Region setting names, which a platform sends at
/// launch and whenever that setting changes. The device holds it in memory
/// only: it is neither stored nor synced, and a device never told reads US
/// customary.
public sealed record SetMeasurementSystem(MeasurementSystem System) : Intent {
    #region Actions - Routing

    internal override IReadOnlyList<Change> Route(OdeApp app) => app.Turn(_ => app.Device.Measure(System));

    #endregion
}
