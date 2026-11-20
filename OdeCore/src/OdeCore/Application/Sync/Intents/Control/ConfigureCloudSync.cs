using OdeCore.Application;

namespace OdeCore.Contracts;

/// Sync starts on this device: whether the person turned it on, whether this
/// build can reach Ode's CloudKit container at all, and whether the build holds
/// the container entitlement at launch.
public sealed record ConfigureCloudSync(bool IsEnabled, bool CanReachCloud, bool HasEntitlement = true) : CloudSyncControlIntent {
    #region Actions - Sync

    internal override List<CloudSyncStep> Steps(CloudSyncControl control) {
        control.IsEnabled = IsEnabled;
        control.CanReachCloud = CanReachCloud;
        control.HasEntitlement = HasEntitlement;
        control.HasConfigured = true;
        control.Phase = control.IsEnabled ? CloudSyncPhase.Checking : CloudSyncPhase.Disabled;
        return [];
    }

    #endregion
}
