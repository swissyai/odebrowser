import Foundation
import Security
import XCTest

@testable import Ode

@MainActor
final class BrowserBoostScriptSafetyTests: XCTestCase {
    // MARK: - Actions - Safety Gate

    func testUnapprovedScriptNeverExecutesEvenWhenBoostIsEnabledWhileStylesStillApply() async {
        let storage = InMemoryBoostScriptApprovalStorage()
        let store = BrowserBoostScriptApprovalStore(storage: storage)
        let session = BrowserBoostSession(approvalStore: store)
        let document = RecordingBoostDocument()
        let spaceID = UUID()
        let site = "example.com"
        session.siteURL = { URL(string: "https://example.com/article") }
        session.attach(document)

        var boost = SiteBoost(blankFor: site)
        boost.isEnabled = true
        boost.customCss = "body { color: rgb(255, 0, 0); }"
        boost.customJs = "window.__unapprovedBoost = true;"

        session.follow(SpaceBoosts(sites: [boost]), in: spaceID)
        session.documentReady(site: site)
        await settleScriptTasks()

        XCTAssertTrue(session.hasUnapprovedCustomScript)
        XCTAssertTrue(session.showsUnapprovedScriptBanner)
        XCTAssertFalse(session.isCurrentScriptApproved)
        XCTAssertTrue(document.executedScripts.isEmpty, "Unapproved custom JavaScript must never execute.")
        XCTAssertFalse(document.appliedStyles.isEmpty, "CSS styles still apply while custom JavaScript is blocked.")
        XCTAssertEqual(document.lastPreparedKeepsScript, false)
    }

    func testImportedOrOtherSpaceBoostNeverExecutesUntilApprovedInThatSpace() async {
        let storage = InMemoryBoostScriptApprovalStorage()
        let store = BrowserBoostScriptApprovalStore(storage: storage)
        let primarySpace = UUID()
        let importedSpace = UUID()
        let site = "example.com"
        let script = "document.documentElement.dataset.boost = 'ok';"

        store.approve(spaceID: primarySpace, site: site, script: script)

        let importedSession = BrowserBoostSession(approvalStore: store)
        let document = RecordingBoostDocument()
        importedSession.siteURL = { URL(string: "https://example.com/") }
        importedSession.attach(document)

        var boost = SiteBoost(blankFor: site)
        boost.isEnabled = true
        boost.customJs = script

        importedSession.follow(SpaceBoosts(sites: [boost]), in: importedSpace)
        importedSession.documentReady(site: site)
        await settleScriptTasks()

        XCTAssertTrue(document.executedScripts.isEmpty, "Approval in another Space must never allow execution.")
        XCTAssertTrue(importedSession.hasUnapprovedCustomScript)

        importedSession.approveCurrentScript()
        await settleScriptTasks()

        XCTAssertEqual(document.executedScripts.count, 1)
        XCTAssertEqual(document.executedScripts.first?.source, script)
        XCTAssertEqual(document.executedScripts.first?.site, site)
    }

    func testExplicitApprovalRunsImmediatelyAndOnSubsequentLoadsIncludingScriptOnlyBoost() async {
        let storage = InMemoryBoostScriptApprovalStorage()
        let store = BrowserBoostScriptApprovalStore(storage: storage)
        let session = BrowserBoostSession(approvalStore: store)
        let document = RecordingBoostDocument()
        let spaceID = UUID()
        let site = "example.com"
        let script = "window.__scriptOnlyBoost = 1;"
        session.siteURL = { URL(string: "https://example.com/") }
        session.attach(document)

        var boost = SiteBoost(blankFor: site)
        boost.isEnabled = true
        boost.customJs = script

        session.follow(SpaceBoosts(sites: [boost]), in: spaceID)
        session.documentReady(site: site)
        await settleScriptTasks()

        XCTAssertTrue(document.executedScripts.isEmpty)
        XCTAssertEqual(document.lastPreparedKeepsScript, false)

        session.approveCurrentScript()
        await settleScriptTasks()

        XCTAssertTrue(session.isCurrentScriptApproved)
        XCTAssertFalse(session.hasUnapprovedCustomScript)
        XCTAssertEqual(document.lastPreparedKeepsScript, true, "JS-only Boost keeps the document bridge active.")
        XCTAssertEqual(document.executedScripts.count, 1)

        // Navigating/reloading fires documentReady again; the approved script runs once per load.
        session.documentReady(site: site)
        await settleScriptTasks()

        XCTAssertEqual(document.executedScripts.count, 2)
    }

    func testEditingCustomScriptInvalidatesApprovalImmediatelyAndDoesNotAllowRollback() async {
        let storage = InMemoryBoostScriptApprovalStorage()
        let store = BrowserBoostScriptApprovalStore(storage: storage)
        let session = BrowserBoostSession(approvalStore: store)
        let document = RecordingBoostDocument()
        let spaceID = UUID()
        let site = "example.com"
        let scriptV1 = "window.__boostVersion = 1;"
        let scriptV2 = "window.__boostVersion = 2;"
        session.siteURL = { URL(string: "https://example.com/") }
        session.save = { [weak session] saved in
            session?.follow(SpaceBoosts(sites: [saved]), in: spaceID)
        }
        session.attach(document)

        var boost = SiteBoost(blankFor: site)
        boost.isEnabled = true
        boost.customJs = scriptV1
        session.follow(SpaceBoosts(sites: [boost]), in: spaceID)
        session.approveCurrentScript()
        await settleScriptTasks()
        XCTAssertEqual(document.executedScripts.count, 1)

        session.beginEditing()
        session.change { $0.customJs = scriptV2 }
        session.endEditing()
        session.documentReady(site: site)
        await settleScriptTasks()

        XCTAssertFalse(session.isCurrentScriptApproved)
        XCTAssertTrue(session.hasUnapprovedCustomScript)
        XCTAssertEqual(document.executedScripts.count, 1, "Edited script must not run until re-approved.")

        session.approveCurrentScript()
        await settleScriptTasks()
        XCTAssertEqual(document.executedScripts.count, 2)
        XCTAssertEqual(document.executedScripts.last?.source, scriptV2)
        XCTAssertFalse(
            store.isApproved(spaceID: spaceID, site: site, script: scriptV1),
            "Approving a new script revision revokes the older revision hash."
        )
    }

    func testRevokingRemovingOrDisablingBlocksExecution() async {
        let storage = InMemoryBoostScriptApprovalStorage()
        let store = BrowserBoostScriptApprovalStore(storage: storage)
        let session = BrowserBoostSession(approvalStore: store)
        let document = RecordingBoostDocument()
        let spaceID = UUID()
        let site = "example.com"
        let script = "window.__boostActive = true;"
        session.siteURL = { URL(string: "https://example.com/") }
        session.save = { [weak session] saved in
            session?.follow(SpaceBoosts(sites: [saved]), in: spaceID)
        }
        session.remove = { [weak session] _ in
            session?.follow(SpaceBoosts(sites: []), in: spaceID)
        }
        session.attach(document)

        var boost = SiteBoost(blankFor: site)
        boost.isEnabled = true
        boost.customJs = script
        session.follow(SpaceBoosts(sites: [boost]), in: spaceID)
        session.approveCurrentScript()
        await settleScriptTasks()
        XCTAssertEqual(document.executedScripts.count, 1)

        session.revokeCurrentScriptApproval()
        session.documentReady(site: site)
        await settleScriptTasks()
        XCTAssertEqual(document.executedScripts.count, 1)

        session.approveCurrentScript()
        await settleScriptTasks()
        XCTAssertEqual(document.executedScripts.count, 2)

        session.setEnabled(false)
        session.documentReady(site: site)
        await settleScriptTasks()
        XCTAssertEqual(document.executedScripts.count, 2)

        session.setEnabled(true)
        session.removeBoost()
        session.follow(SpaceBoosts(sites: [boost]), in: spaceID)
        session.documentReady(site: site)
        await settleScriptTasks()
        XCTAssertEqual(document.executedScripts.count, 2, "Removing the Boost revokes prior local script approval.")
    }

    func testImmediateRevocationDisableDetachOrRemovalCancelsQueuedScriptExecution() async {
        let storage = InMemoryBoostScriptApprovalStorage()
        let store = BrowserBoostScriptApprovalStore(storage: storage)
        let session = BrowserBoostSession(approvalStore: store)
        let document = RecordingBoostDocument()
        let spaceID = UUID()
        let site = "example.com"
        let script = "window.__queuedBoost = true;"
        session.siteURL = { URL(string: "https://example.com/") }
        session.save = { [weak session] saved in
            session?.follow(SpaceBoosts(sites: [saved]), in: spaceID)
        }
        session.remove = { [weak session] _ in
            session?.follow(SpaceBoosts(sites: []), in: spaceID)
        }
        session.attach(document)

        var boost = SiteBoost(blankFor: site)
        boost.isEnabled = true
        boost.customJs = script
        session.follow(SpaceBoosts(sites: [boost]), in: spaceID)

        // Same-turn revoke before the scheduled Task executes must block execution.
        session.approveCurrentScript()
        session.revokeCurrentScriptApproval()
        await settleScriptTasks()
        XCTAssertTrue(document.executedScripts.isEmpty, "Revoking immediately must cancel queued script execution.")

        // Same-turn disable must block execution.
        session.approveCurrentScript()
        session.setEnabled(false)
        await settleScriptTasks()
        XCTAssertTrue(document.executedScripts.isEmpty, "Disabling immediately must cancel queued script execution.")

        // Same-turn removal must block execution and clear approval.
        session.setEnabled(true)
        session.removeBoost()
        await settleScriptTasks()
        XCTAssertTrue(document.executedScripts.isEmpty, "Removing immediately must cancel queued script execution.")
        XCTAssertFalse(store.isApproved(spaceID: spaceID, site: site, script: script))

        // Same-turn detach must block execution.
        session.follow(SpaceBoosts(sites: [boost]), in: spaceID)
        session.approveCurrentScript()
        session.detach()
        await settleScriptTasks()
        XCTAssertTrue(document.executedScripts.isEmpty, "Detaching immediately must cancel queued script execution.")
    }

    // MARK: - Actions - Keychain & Engine Document

    func testKeychainStorageUsesDeviceOnlyNonSynchronizableAttributesAndPersistsRoundTrip() {
        let client = RecordingBoostKeychainClient()
        let storage = KeychainBoostScriptApprovalStorage(
            client: client,
            service: "test.service",
            account: "test.account",
            fallback: nil
        )
        let writer = BrowserBoostScriptApprovalStore(storage: storage)
        let spaceID = UUID()
        let site = "Example.com"
        let script = "console.log('boost');"

        writer.approve(spaceID: spaceID, site: site, script: script)

        XCTAssertEqual(client.lastAddedAttributes?[kSecAttrSynchronizable] as? Bool, false)
        XCTAssertEqual(
            client.lastAddedAttributes?[kSecAttrAccessible] as? String,
            kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String
        )
        XCTAssertEqual(client.lastAddedAttributes?[kSecUseDataProtectionKeychain] as? Bool, true)

        let reader = BrowserBoostScriptApprovalStore(storage: storage)
        XCTAssertTrue(reader.isApproved(spaceID: spaceID, site: "example.com", script: script))
        XCTAssertFalse(reader.isApproved(spaceID: spaceID, site: "example.com", script: "\(script) "))
    }

    func testScriptedBoostDocumentRunsCustomScriptInMainFrameWithSiteGuard() async {
        let scripting = RecordingPageContentScripting()
        let document = BrowserScriptedBoostDocument(scripting: scripting) { _ in }

        await document.runCustomScript("window.__ran = 1;", forSite: "example.com")

        XCTAssertEqual(scripting.mainFrameCalls.count, 1)
        let call = scripting.mainFrameCalls[0]
        XCTAssertTrue(call.body.contains("example.com"))
        XCTAssertTrue(call.body.contains("window.__ran = 1;"))
    }

    private func settleScriptTasks() async {
        for _ in 0..<10 {
            await Task.yield()
        }
    }
}

@MainActor
private final class RecordingBoostDocument: BrowserBoostDocument {
    struct ScriptCall: Equatable {
        let source: String
        let site: String
    }

    var lastPreparedStyles: [String: String]?
    var lastPreparedKeepsScript: Bool?
    var appliedStyles: [String] = []
    var executedScripts: [ScriptCall] = []

    func prepare(styles: [String: String], keepsScript: Bool) {
        lastPreparedStyles = styles
        lastPreparedKeepsScript = keepsScript
    }

    func run(_ body: String, arguments: [String: Any]) async {
        if let css = arguments["css"] as? String {
            appliedStyles.append(css)
        }
    }

    func runCustomScript(_ source: String, forSite site: String) async {
        executedScripts.append(ScriptCall(source: source, site: site))
    }

    func close() {}
}

private final class RecordingBoostKeychainClient: SecurityCredentialKeychainClient, @unchecked Sendable {
    private let lock = NSLock()
    private var storedData: Data?
    private(set) var lastAddedAttributes: [CFString: Any]?

    func copyMatching(_ query: [CFString: Any]) -> (status: OSStatus, result: CFTypeRef?) {
        lock.withLock {
            guard let storedData else { return (errSecItemNotFound, nil) }
            return (errSecSuccess, storedData as CFData)
        }
    }

    func update(_ query: [CFString: Any], attributes: [CFString: Any]) -> OSStatus {
        lock.withLock {
            guard storedData != nil, let data = attributes[kSecValueData] as? Data else {
                return errSecItemNotFound
            }
            storedData = data
            return errSecSuccess
        }
    }

    func add(_ attributes: [CFString: Any]) -> OSStatus {
        lock.withLock {
            lastAddedAttributes = attributes
            storedData = attributes[kSecValueData] as? Data
            return errSecSuccess
        }
    }

    func delete(_ query: [CFString: Any]) -> OSStatus {
        lock.withLock {
            storedData = nil
            return errSecSuccess
        }
    }
}

@MainActor
private final class RecordingPageContentScripting: BrowserPageContentScripting {
    struct Call {
        let body: String
        let arguments: [String: Any]
    }

    var mainFrameCalls: [Call] = []

    func install(
        _ script: BrowserContentScript,
        receive: @escaping @MainActor (BrowserContentMessage) -> Void
    ) -> Bool {
        true
    }

    func callAsyncJavaScript(
        _ body: String,
        arguments: [String: Any],
        in frame: BrowserContentFrame
    ) async throws -> Any? {
        nil
    }

    func callAsyncJavaScriptInMainFrame(_ body: String, arguments: [String: Any]) async throws -> Any? {
        mainFrameCalls.append(Call(body: body, arguments: arguments))
        return nil
    }
}
