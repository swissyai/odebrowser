import Observation

@Observable
@MainActor
final class BrowserPasskeyAccessController {
    // MARK: - Types

    typealias CapabilityCheck = @MainActor () -> Bool
    typealias LocalAuthenticationCheck = @MainActor () -> Bool
    typealias DeviceConfigurationCheck =
        @MainActor () -> PasskeyDeviceConfiguration
    typealias AuthorizationCheck = @MainActor () -> PasskeyAuthorizationState
    typealias AuthorizationRequester =
        @MainActor () async -> PasskeyAuthorizationState

    // MARK: - Variables

    private(set) var status = PasskeyAccessStatus.checking
    private(set) var isRequesting = false
    /// Whether Touch ID / local owner authentication works on this device
    /// independently of Apple's managed iCloud Passkey entitlement.
    private(set) var isLocalTouchIDAvailable = false

    @ObservationIgnored private let core: OdeCore
    @ObservationIgnored private let capabilityCheck: CapabilityCheck
    @ObservationIgnored private let localAuthenticationCheck: LocalAuthenticationCheck
    @ObservationIgnored private let deviceConfigurationCheck: DeviceConfigurationCheck
    @ObservationIgnored private let authorizationCheck: AuthorizationCheck
    @ObservationIgnored private let authorizationRequester: AuthorizationRequester
    @ObservationIgnored private var authorizationTask: Task<PasskeyAuthorizationState, Never>?

    var canRequestAccess: Bool {
        status.canRequestAccess && !isRequesting
    }

    /// Local profile passkeys and hardware security keys work without Apple's
    /// managed browser passkey entitlement.
    var canUseLocalPasskeys: Bool { true }

    // MARK: - Initializers

    init(
        core: OdeCore,
        capabilityCheck: @escaping CapabilityCheck =
            BrowserPasskeyAccessSystem.hasManagedCapability,
        localAuthenticationCheck: @escaping LocalAuthenticationCheck =
            BrowserPasskeyAccessSystem.canAuthenticateLocally,
        deviceConfigurationCheck: @escaping DeviceConfigurationCheck =
            BrowserPasskeyAccessSystem.deviceConfiguration,
        authorizationCheck: @escaping AuthorizationCheck =
            BrowserPasskeyAccessSystem.authorizationState,
        authorizationRequester: @escaping AuthorizationRequester =
            BrowserPasskeyAccessSystem.requestAuthorization
    ) {
        self.core = core
        self.capabilityCheck = capabilityCheck
        self.localAuthenticationCheck = localAuthenticationCheck
        self.deviceConfigurationCheck = deviceConfigurationCheck
        self.authorizationCheck = authorizationCheck
        self.authorizationRequester = authorizationRequester
    }

    // MARK: - Actions - Status

    func refreshStatus() {
        isLocalTouchIDAvailable = localAuthenticationCheck()
        status = evaluatedStatus()
    }

    /// Navigation may check capability, but only an explicit user action may
    /// request browser-wide access to saved accounts. The system can return an
    /// undetermined state again after a relaunch or a keychain availability change.
    func prepareForBrowsing() async {
        refreshStatus()
    }

    // MARK: - Actions - Requests

    func requestAccess() async {
        isLocalTouchIDAvailable = localAuthenticationCheck()
        if let authorizationTask {
            status = evaluatedStatus(authorizationState: await authorizationTask.value)
            return
        }
        guard canRequestAccess else { return }
        isRequesting = true
        defer {
            isRequesting = false
            authorizationTask = nil
        }

        let task = Task { await authorizationRequester() }
        authorizationTask = task
        let authorizationState = await task.value
        status = evaluatedStatus(authorizationState: authorizationState)
    }

    private func evaluatedStatus(
        authorizationState: PasskeyAuthorizationState? = nil
    ) -> PasskeyAccessStatus {
        guard capabilityCheck() else {
            return .managedCapabilityRequired
        }

        // A core that cannot answer keeps checking, which never requests
        // system consent.
        let access = PasskeyAccess(
            hasManagedCapability: true, deviceConfiguration: deviceConfigurationCheck(),
            authorizationState: authorizationState ?? authorizationCheck())
        return (try? core.query(access))?.status ?? .checking
    }
}
