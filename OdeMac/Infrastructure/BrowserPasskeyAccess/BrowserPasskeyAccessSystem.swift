import Foundation
import LocalAuthentication
import Security

@MainActor
enum BrowserPasskeyAccessSystem {
    // MARK: - Static Variables

    nonisolated private static let managedEntitlement =
        "com.apple.developer.web-browser.public-key-credential"

    // MARK: - Actions - Capability

    nonisolated static func hasManagedCapability() -> Bool {
        guard let task = SecTaskCreateFromSelf(nil),
            let value = SecTaskCopyValueForEntitlement(
                task,
                managedEntitlement as CFString,
                nil
            )
        else {
            return false
        }
        return value as? Bool == true
    }

    nonisolated static func canAuthenticateLocally() -> Bool {
        var error: NSError?
        return LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: &error)
    }

    nonisolated static func deviceConfiguration() -> PasskeyDeviceConfiguration {
        BrowserPasskeyAuthorizationSystem.deviceConfiguration()
    }

    nonisolated static func authorizationState() -> PasskeyAuthorizationState {
        BrowserPasskeyAuthorizationSystem.authorizationState()
    }

    static func requestAuthorization() async -> PasskeyAuthorizationState {
        await BrowserPasskeyAuthorizationSystem.requestAuthorization()
    }
}
