import Foundation
import LocalAuthentication

@MainActor
enum BrowserPasskeyAccessSystem {
    // MARK: - Static Variables

    private static let buildManifestKey =
        "OdeBrowserPasskeyManagedCapability"

    // MARK: - Actions - Capability

    static func hasManagedCapability() -> Bool {
        // iOS does not expose SecTask in its public SDK. This source-controlled
        // manifest remains false until the corresponding managed entitlement is
        // provisioned and added to OdeMobile.entitlements.
        Bundle.main.object(forInfoDictionaryKey: buildManifestKey) as? Bool == true
    }

    nonisolated static func canAuthenticateLocally() -> Bool {
        var error: NSError?
        return LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: &error)
    }

    static func deviceConfiguration() -> PasskeyDeviceConfiguration {
        BrowserPasskeyAuthorizationSystem.deviceConfiguration()
    }

    static func authorizationState() -> PasskeyAuthorizationState {
        BrowserPasskeyAuthorizationSystem.authorizationState()
    }

    static func requestAuthorization() async -> PasskeyAuthorizationState {
        await BrowserPasskeyAuthorizationSystem.requestAuthorization()
    }
}
