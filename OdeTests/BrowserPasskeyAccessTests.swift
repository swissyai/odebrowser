import XCTest

@testable import Ode

@MainActor
final class BrowserPasskeyAccessTests: XCTestCase {
    func testControllerRequestsAccessOnlyAfterAnExplicitEligibleAction() async {
        var requestCount = 0
        var systemAuthorization = PasskeyAuthorizationState.notDetermined
        let controller = BrowserPasskeyAccessController(
            core: OdeCore(),
            capabilityCheck: { true },
            deviceConfigurationCheck: { .configured },
            authorizationCheck: { systemAuthorization },
            authorizationRequester: {
                requestCount += 1
                systemAuthorization = .authorized
                return .authorized
            }
        )

        XCTAssertEqual(requestCount, 0)
        XCTAssertEqual(controller.status, .checking)

        controller.refreshStatus()
        XCTAssertEqual(controller.status, .notDetermined)
        XCTAssertTrue(controller.canRequestAccess)

        await controller.requestAccess()
        await controller.requestAccess()

        XCTAssertEqual(requestCount, 1)
        XCTAssertEqual(controller.status, .authorized)
        XCTAssertFalse(controller.canRequestAccess)
        XCTAssertFalse(controller.isRequesting)
    }

    func testControllerNeverRequestsWithoutTheManagedCapability() async {
        var deviceConfigurationCheckCount = 0
        var authorizationCheckCount = 0
        var requestCount = 0
        let controller = BrowserPasskeyAccessController(
            core: OdeCore(),
            capabilityCheck: { false },
            deviceConfigurationCheck: {
                deviceConfigurationCheckCount += 1
                return .configured
            },
            authorizationCheck: {
                authorizationCheckCount += 1
                return .notDetermined
            },
            authorizationRequester: {
                requestCount += 1
                return .authorized
            }
        )

        controller.refreshStatus()
        await controller.requestAccess()

        XCTAssertEqual(controller.status, .managedCapabilityRequired)
        XCTAssertEqual(deviceConfigurationCheckCount, 0)
        XCTAssertEqual(authorizationCheckCount, 0)
        XCTAssertEqual(requestCount, 0)
        XCTAssertFalse(controller.canRequestAccess)
    }

    func testCheckingStatusAcrossRelaunchesNeverRequestsSystemConsent() async {
        var requests = 0
        for state in [PasskeyAuthorizationState.notDetermined, .authorized, .denied] {
            for _ in 0..<2 {
                let controller = BrowserPasskeyAccessController(
                    core: OdeCore(),
                    capabilityCheck: { true },
                    deviceConfigurationCheck: { .configured },
                    authorizationCheck: { state },
                    authorizationRequester: {
                        requests += 1
                        return .authorized
                    }
                )
                await controller.prepareForBrowsing()
                controller.refreshStatus()
                XCTAssertEqual(
                    requests, 0,
                    "Navigation and status checks must never request passkey consent, even after a relaunch.")
            }
        }
    }

    func testLocalTouchIDAndLocalPasskeysStayAvailableWithoutManagedCapability() {
        let withTouchID = BrowserPasskeyAccessController(
            core: OdeCore(),
            capabilityCheck: { false },
            localAuthenticationCheck: { true },
            deviceConfigurationCheck: { .configured },
            authorizationCheck: { .notDetermined },
            authorizationRequester: { .denied }
        )

        withTouchID.refreshStatus()
        XCTAssertEqual(withTouchID.status, .managedCapabilityRequired)
        XCTAssertFalse(withTouchID.canRequestAccess)
        XCTAssertTrue(withTouchID.isLocalTouchIDAvailable)
        XCTAssertTrue(withTouchID.canUseLocalPasskeys)

        let withoutTouchID = BrowserPasskeyAccessController(
            core: OdeCore(),
            capabilityCheck: { false },
            localAuthenticationCheck: { false },
            deviceConfigurationCheck: { .configured },
            authorizationCheck: { .notDetermined },
            authorizationRequester: { .denied }
        )
        withoutTouchID.refreshStatus()
        XCTAssertFalse(withoutTouchID.isLocalTouchIDAvailable)
        XCTAssertTrue(withoutTouchID.canUseLocalPasskeys)
    }

    func testPasswordRevealAndExportWorkWithLocalAuthEvenWhenOdePasswordsAndManagedCapabilityAreOff() async throws {
        let vault = InMemoryCredentialVault()
        let browser = BrowserStore(seed: .preview, credentialVault: vault)
        let space = try XCTUnwrap(browser.spaceModels.first)
        let descriptor = try await browser.saveCredential(
            username: "passkey-fallback@example.com",
            password: "local-auth-password",
            for: try XCTUnwrap(URL(string: "https://accounts.example/login")),
            in: space.id
        )
        browser.updateCredentialPreferences(
            CredentialPreferences(
                isEnabled: false,
                syncsOdePasswordsWithICloud: false,
                alsoOffersSaveToSystemPasswords: false
            ),
            in: space.id
        )

        let allowed = BrowserCredentialSensitiveAccess(
            browser: browser,
            authenticator: PasskeyLocalAuthenticatorStub(allowsAccess: true)
        )
        let revealed = try await allowed.revealCredential(id: descriptor.id, in: space.id)
        XCTAssertEqual(revealed.password, "local-auth-password")

        let exported = try await allowed.exportCredentials(in: space.id)
        let csv = try XCTUnwrap(String(data: exported.contents, encoding: .utf8))
        XCTAssertTrue(csv.contains("passkey-fallback@example.com"))

        let denied = BrowserCredentialSensitiveAccess(
            browser: browser,
            authenticator: PasskeyLocalAuthenticatorStub(allowsAccess: false)
        )
        do {
            _ = try await denied.revealCredential(id: descriptor.id, in: space.id)
            XCTFail("Cancelling local authentication must reject reveal cleanly")
        } catch {
            XCTAssertEqual(error as? BrowserCredentialSensitiveAccessError, .authenticationDenied)
        }
    }
}

@MainActor
private final class PasskeyLocalAuthenticatorStub: BrowserDeviceAuthenticating {
    let allowsAccess: Bool

    init(allowsAccess: Bool) {
        self.allowsAccess = allowsAccess
    }

    func authenticate(reason: String) async -> Bool {
        allowsAccess
    }
}
