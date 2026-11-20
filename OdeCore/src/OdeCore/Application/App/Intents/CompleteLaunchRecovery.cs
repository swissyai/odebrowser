using OdeCore.Application;

namespace OdeCore.Contracts;

/// Wakes the storage worker to write the launch's pre-repair recovery
/// checkpoint off the main thread once the first window is on screen.
public sealed record CompleteLaunchRecovery : Intent {
    #region Actions - Routing

    internal override IReadOnlyList<Change> Route(OdeApp app) {
        app.Storage?.RequestRecoveryCheckpoint();
        return [];
    }

    #endregion
}
