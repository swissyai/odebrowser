import Foundation
import Security

extension CloudKitBrowserCloudSyncRemoteService {
    /// Whether this process is entitled to `containerIdentifier`, read the way
    /// the platform signs it.
    static func currentProcessContainsContainer(
        _ containerIdentifier: String
    ) -> Bool {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        let value = SecTaskCopyValueForEntitlement(
            task,
            containerEntitlementName as CFString,
            nil
        )
        return containerEntitlement(value, contains: containerIdentifier)
    }
}

extension BrowserCloudSyncController {
    /// Whether this build may open its iCloud container at all. One signed
    /// without the entitlement never can, so setup does not wait on iCloud.
    var checksCloud: Bool {
        guard let containerIdentifier else { return false }
        return CloudKitBrowserCloudSyncRemoteService.currentProcessContainsContainer(containerIdentifier)
    }
}
