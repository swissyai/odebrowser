#if DEBUG || ODE_REVIEW_BUILD

    import AppKit
    import SwiftUI

    /// The harness's commands for Ode's secondary surfaces: a Space's
    /// archive, history and downloads lists, the page each kind of failed
    /// navigation shows, and a site's permission question, each shown where
    /// `snapshotWindow` can draw it.
    extension BrowserMacHarness {
        // MARK: - Actions - Utility lists

        /// Shows the shown Space's `name` list (archive, history or
        /// downloads) in the sidebar, as its buttons do, or closes the list
        /// shown when `name` is nil.
        func showUtility(_ name: String?) throws -> [String: Any] {
            let chrome = try context().chrome
            guard let name else {
                chrome.utilityPresentation.dismiss()
                return [:]
            }
            guard let surface = BrowserUtilitySurface.named(name) else {
                throw Failure(description: "No list is named \(name)")
            }
            chrome.presentUtility(surface)
            return ["surface": surface.name, "switcherExpanded": chrome.utilityPresentation.isSwitcherExpanded]
        }

        // MARK: - Actions - Failed navigations

        /// Draws the page a navigation that failed with the error `name`
        /// shows, on the shown Space's look, in a window titled "Navigation
        /// failure" of the size asked for.
        func showNavigationFailure(_ arguments: [String: Any]) throws -> [String: Any] {
            let name = arguments["error"] as? String
            guard let error = NavigationError.named(name) else {
                throw Failure(description: "No navigation error is named \(name ?? "")")
            }
            let address = arguments["url"] as? String ?? "https://example.com/"
            let failure = PageFailure(
                error: error, url: address, replacedDocument: true, domain: NSURLErrorDomain, code: 0)
            let width = CGFloat(arguments["width"] as? Double ?? 960)
            let height = CGFloat(arguments["height"] as? Double ?? 720)
            let layout: BrowserNavigationFailureLayout =
                arguments["layout"] as? String == "compact" ? .compact : .regular
            return show(
                BrowserNavigationFailureView(
                    failure: failure, layout: layout,
                    canGoBack: arguments["canGoBack"] as? Bool ?? true,
                    canProceed: error == .secureConnectionFailed, retry: {}, goBack: {}, proceed: {}
                ),
                titled: "Navigation failure", width: width, height: height, padding: 0)
        }

        // MARK: - Actions - Reports

        /// Stages one synthetic report in this harness's isolated store. It
        /// has no uploader, page data, or dependency on system crash records.
        func showCrashNotice() throws -> [String: Any] {
            guard let reports = shell.application?.crashReports, !reports.canSend else {
                throw Failure(description: "Report fixtures require a local-only isolated store")
            }
            reports.sending = .ask
            let report = BrowserCrashReport(
                id: "harness-\(UUID().uuidString)", kind: .crash, occurredAt: .now,
                build: "899", summary: "Synthetic report", details: "No system crash record was read.")
            reports.collect([report])
            return ["reportID": report.id, "unnoticed": reports.unnoticed.count, "canSend": reports.canSend]
        }

        /// Answers the report notice as Review does, without opening the
        /// list, so what it covers can be drawn. The answer is kept in the
        /// isolated session's own reports folder.
        func dismissReportNotice() throws -> [String: Any] {
            guard let reports = shell.application?.crashReports else {
                throw Failure(description: "The browser is not running")
            }
            let asked = reports.unnoticed
            reports.reviewNotice(about: asked)
            return ["answered": asked.count]
        }

        // MARK: - Actions - Permission questions

        /// Draws the question a site asks before using `permission`, as the
        /// site's address button shows it, in a window titled "Permission".
        /// Shows the quick panel a right-click on the Space `name`, or the
        /// shown one, opens at the bottom of the sidebar, in a window titled
        /// "Space", on its removal's confirmation when `confirming`.
        func showSpacePanel(named name: String?, confirming: Bool) throws -> [String: Any] {
            let browser = try context().browser
            guard
                let space = name.flatMap({ name in browser.spaceModels.first { $0.settings.name == name } })
                    ?? browser.shownSpace
            else { throw Failure(description: "No Space is named \(name ?? "")") }
            let host = BrowserSpaceQuickPanelHost(
                browser: browser, dataDeleter: shell.application?.pagePoolRegistry, openEditor: { _ in })
            return show(
                BrowserSpaceQuickPanel(
                    space: space, host: host, moveLeft: {}, moveRight: nil, startsConfirmingRemoval: confirming,
                    dismiss: {}),
                titled: "Space", width: BrowserSpaceQuickPanel.width, padding: 0)
        }

        /// Removes the Space `name` as the panel's Remove does, and answers
        /// the Spaces that stay and what each browser window shows.
        func removeSpaceAsPanel(named name: String) async throws -> [String: Any] {
            let browser = try context().browser
            guard let space = browser.spaceModels.first(where: { $0.settings.name == name }),
                let dataDeleter = shell.application?.pagePoolRegistry,
                let plan = BrowserSpaceDeletionPlan(BrowserSpaceDeletionRequest(spaceID: space.id), in: browser)
            else { throw Failure(description: "No Space is named \(name)") }
            try await plan.run(in: browser, successor: nil, dataDeleter: dataDeleter)
            return ["spaces": browser.spaceModels.map(\.settings.name)]
        }

        /// The titles in the Archive of the Space `name`, newest last.
        func spaceArchive(named name: String) throws -> [String: Any] {
            let browser = try context().browser
            guard let space = browser.spaceModels.first(where: { $0.settings.name == name }) else {
                throw Failure(description: "No Space is named \(name)")
            }
            return ["titles": space.archive.entries.map(\.tab.title)]
        }

        /// Shows the prompt that offers to save a password just submitted on
        /// `site` for `username`, in a window titled "Password"; nothing is
        /// saved unless a button is pressed, and the launch keeps passwords in
        /// memory.
        func showPasswordPrompt(_ arguments: [String: Any]) throws -> [String: Any] {
            let context = try context()
            guard let space = context.browser.shownSpace,
                let url = URL(string: arguments["site"] as? String ?? "https://example.com/login"),
                let origin = CredentialOrigin(url: url)
            else { throw Failure(description: "No Space or site for the prompt") }
            let candidate = BrowserCredentialSaveCandidate(
                id: UUID(), origin: origin, topLevelOrigin: origin,
                username: arguments["username"] as? String ?? "sam@example.com", password: "fixture-password",
                passwordKind: .current, isCrossOriginFrame: false, submittedAt: Date())
            let port = BrowserCredentialSavePort(
                spaceID: space.id, presentedCandidateID: { candidate.id }, dismiss: {}, offerToSystemPasswords: nil)
            let metrics = BrowserCredentialPromptMetrics.pointer
            return show(
                BrowserCredentialSavePrompt(
                    candidate: candidate, port: port, browser: context.browser, metrics: metrics),
                titled: "Password", width: (metrics.savePromptWidth.boundedWidth ?? 320) + 2 * OdeSpacing.medium)
        }

        func showPermissionPrompt(_ arguments: [String: Any]) throws -> [String: Any] {
            let name = arguments["permission"] as? String ?? "camera"
            guard let permission = SitePermission.all.first(where: { $0.name == name }) else {
                throw Failure(description: "No permission is named \(name)")
            }
            guard let url = URL(string: arguments["site"] as? String ?? "https://example.com"),
                let origin = SiteOrigin(url: url),
                let topLevelURL = URL(string: arguments["topLevelSite"] as? String ?? url.absoluteString),
                let topLevelOrigin = SiteOrigin(url: topLevelURL)
            else { throw Failure(description: "The site has no origin") }
            let request = BrowserPagePermissionController.Request(
                permission: permission, origin: origin, topLevelOrigin: topLevelOrigin,
                spaceName: try context().browser.shownSpace?.settings.name ?? "Personal")
            return show(
                BrowserPagePermissionPrompt(request: request, controller: BrowserPagePermissionController()),
                titled: "Permission", width: 280 + 2 * OdeSpacing.medium)
        }
    }

#endif
