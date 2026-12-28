import Foundation
import Observation

/// A page's credential capture and fill, on either engine. Messages arrive
/// from the credential content bridge; fills are evaluated back into the
/// document that asked.
@Observable
@MainActor
final class BrowserCredentialSession {
    typealias FillTarget = (formID: String, frame: BrowserContentFrame)
    typealias Evaluate = @MainActor (String, [String: Any], BrowserContentFrame) async throws -> Any?

    let state: BrowserCredentialPageState<FillTarget>
    private(set) var isEnabled: Bool
    @ObservationIgnored private let supportsAccess: Bool
    @ObservationIgnored private var isAllowedBySpace: @MainActor () -> Bool
    @ObservationIgnored private let httpAuthentication: BrowserHTTPAuthenticationSession

    var isEffectiveEnabled: Bool { supportsAccess && isEnabled && isAllowedBySpace() }

    init(
        spaceID: UUID,
        core: OdeCore,
        supportsAccess: Bool,
        isEnabled: Bool,
        isAllowedBySpace: @escaping @MainActor () -> Bool = { true },
        httpAuthentication: BrowserHTTPAuthenticationSession
    ) {
        state = BrowserCredentialPageState(spaceID: spaceID, core: core)
        self.supportsAccess = supportsAccess
        self.isAllowedBySpace = isAllowedBySpace
        self.isEnabled = supportsAccess && isEnabled && isAllowedBySpace()
        self.httpAuthentication = httpAuthentication
    }

    func setEnabled(_ isEnabled: Bool) {
        let resolvedValue = supportsAccess && isEnabled && isAllowedBySpace()
        guard self.isEnabled != resolvedValue else { return }
        self.isEnabled = resolvedValue
        httpAuthentication.setCredentialStorageEnabled(resolvedValue)
        if !resolvedValue {
            state.reset()
        }
    }

    func setSpaceAccessCheck(_ check: @escaping @MainActor () -> Bool) {
        isAllowedBySpace = check
        _ = synchronizeEnabledState()
    }

    private func synchronizeEnabledState() -> Bool {
        if isEffectiveEnabled {
            return true
        }
        if isEnabled {
            isEnabled = false
        }
        httpAuthentication.setCredentialStorageEnabled(false)
        state.reset()
        return false
    }

    func receive(_ body: Any, from frame: BrowserContentFrame, topLevelURL: URL?) {
        guard synchronizeEnabledState(),
            let message = BrowserCredentialFormMessage(body: body),
            let frameOrigin = CredentialOrigin(
                securityProtocol: frame.securityProtocol,
                host: frame.host,
                port: frame.port
            ),
            let topLevelURL,
            let topLevelOrigin = CredentialOrigin(url: topLevelURL)
        else { return }

        state.receive(
            message,
            frameOrigin: frameOrigin,
            topLevelOrigin: topLevelOrigin,
            isMainFrame: frame.isMainFrame,
            fillTarget: message.formID.map { ($0, frame) }
        )
    }

    func fill(_ credential: BrowserCredential, for requestID: UUID, evaluate: Evaluate) async throws {
        guard synchronizeEnabledState() else {
            throw BrowserCredentialFillError.staleOrMismatchedRequest
        }
        let context = try state.fillContext(for: requestID, credential: credential)
        let result = try await evaluate(
            "return globalThis.__crestCredentialBridge?.fill(formID, username, password) === true;",
            [
                "formID": context.target.formID,
                "username": credential.descriptor.username,
                "password": credential.password,
            ],
            context.target.frame
        )
        guard result as? Bool == true else {
            throw BrowserCredentialFillError.formChanged
        }
        state.completeFill(username: credential.descriptor.username, requestID: requestID)
    }

    func fillGeneratedPassword(_ password: String, for requestID: UUID, evaluate: Evaluate) async throws {
        guard synchronizeEnabledState() else {
            throw BrowserCredentialFillError.staleOrMismatchedRequest
        }
        let context = try state.generatedPasswordFillContext(for: requestID)
        let result = try await evaluate(
            "return globalThis.__crestCredentialBridge?.fillGenerated(formID, password) === true;",
            [
                "formID": context.target.formID,
                "password": password,
            ],
            context.target.frame
        )
        guard result as? Bool == true else {
            throw BrowserCredentialFillError.formChanged
        }
        state.completeGeneratedPasswordFill(requestID: requestID)
    }
}
