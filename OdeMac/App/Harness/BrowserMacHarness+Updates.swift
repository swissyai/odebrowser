#if DEBUG || ODE_REVIEW_BUILD

    import AppKit
    import SwiftUI

    /// The harness's update commands: show going back to an earlier version
    /// with releases a feed could list, to snapshot without the network.
    extension BrowserMacHarness {
        // MARK: - Actions - Updates

        /// Presents an isolated update fixture in the sidebar, or draws its
        /// release notes without starting an updater or fetching a feed.
        func showSoftwareUpdate(_ arguments: [String: Any]) throws -> [String: Any] {
            guard let updates = shell.application?.softwareUpdates, !updates.isEnabled else {
                throw Failure(description: "Update fixtures require an updater-disabled harness launch")
            }
            let name = arguments["stage"] as? String ?? "available"
            guard BrowserSoftwareUpdateFixture.all.contains(where: { $0.name == name }) else {
                throw Failure(description: "No update fixture is named \(name)")
            }
            updates.presentIsolatedSidebarWidgetFixture("\(name):0.8.99:899")
            if arguments["details"] as? Bool == true {
                guard let windows = shell.windows else { throw Failure(description: "The browser has no windows") }
                surfaceWindow?.close()
                windows.openSoftwareUpdateDetails()
                surfaceWindow = try window(named: BrowserMacWindowKind.updateDetails.title)
                return ["window": BrowserMacWindowKind.updateDetails.title, "scene": "software-update-details"]
            }
            return ["phase": updates.model.phase.name, "fixture": updates.model.isFixture]
        }

        /// Installs the update the sidebar offers, as its Restart button does,
        /// then quits through `terminate:` once the reply is sent, as Sparkle
        /// asks Ode to quit once its installer runs. The fixture installs
        /// nothing; the next launch with the same session is the relaunch.
        func restartToUpdate() throws -> [String: Any] {
            guard let updates = shell.application?.softwareUpdates, !updates.isEnabled, updates.model.isFixture,
                let version = updates.model.versionInstallingAtQuit
            else { throw Failure(description: "No update fixture is ready to install") }
            updates.model.installAndRelaunchNow()
            quitSoon(clean: true)
            return ["version": version, "reopensAfterQuit": updates.reopensAfterQuit]
        }

        /// Every window open now: its kind, its Space, the tab it shows and
        /// the Space's pinned, saved and open tabs in order, a split as the
        /// titles of its tabs; with the browser windows front to back as a
        /// quit keeps them for the next launch.
        func windowsState() throws -> [String: Any] {
            guard let windows = shell.windows, let application = shell.application else {
                throw Failure(description: "The browser is not running")
            }
            var described = windows.openWindowContexts.map { Self.describe($0.context, kind: $0.kind.name) }
            if let privateWindow = windows.privateWindowContext {
                described.append(Self.describe(privateWindow, kind: "private"))
            }
            return ["windows": described, "stacked": application.stackedWindowIDs.map(\.uuidString)]
        }

        /// Sends the commands that act on a window to the browser window
        /// `index`, in the order they opened, or back to the last used one.
        func targetBrowserWindow(index: Int?) throws -> [String: Any] {
            guard let index else {
                Self.targetedBrowserWindowID = nil
                return ["targeted": false]
            }
            let open = shell.windows?.openWindowContexts.filter { $0.kind == .browser } ?? []
            guard open.indices.contains(index) else { throw Failure(description: "No browser window \(index)") }
            Self.targetedBrowserWindowID = open[index].context.windowID
            return ["targeted": true, "windowID": open[index].context.windowID.uuidString]
        }

        private static func describe(_ context: BrowserMacWindowContext, kind: String) -> [String: Any] {
            let browser = context.browser
            var described: [String: Any] = ["kind": kind, "windowID": context.windowID.uuidString]
            guard let space = browser.shownSpace else { return described }
            func title(_ id: UUID) -> String { space.tabs.model(id)?.title ?? "" }
            described["space"] = space.settings.name
            described["tab"] = browser.shownTab?.title ?? ""
            described["startPage"] = browser.shownTab?.surface == .startPage
            described["sections"] = TabPlacement.all.map { placement -> [String: Any] in
                let rows = space.sidebar.section(placement).rows.map { row -> String in
                    row.members.count > 1
                        ? row.kind.name + ": " + row.members.map(title).joined(separator: " | ")
                        : title(row.id)
                }
                return ["placement": placement.name, "rows": rows]
            }
            return described
        }

        /// What this launch read from the one before and what its first window
        /// opened on.
        func launchState() throws -> [String: Any] {
            guard let application = shell.application else { throw Failure(description: "The browser is not running") }
            return [
                "startupBehavior": application.startupBehavior.name,
                "afterUpdate": shell.launchRecord?.previousLaunchEndedForUpdate ?? false,
                "afterUncleanExit": shell.launchRecord?.previousLaunchEndedUncleanly ?? false,
            ]
        }

        /// Shows the earlier versions sheet in a window titled "Earlier
        /// versions": the list (`stage` "list") or a version ready to go back
        /// to with what it cannot keep ("ready").
        func showEarlierVersions(stage: String) -> [String: Any] {
            let releases = [("0.8.79", "202610300915", 5), ("0.8.78", "202610230910", 12)].map { version, build, days in
                BrowserSoftwareUpdateRelease(
                    version: version, build: build, publishedAt: Date(timeIntervalSinceNow: -Double(days) * 86_400),
                    archive: URL(string: "https://odebrowser.com/updates/Ode-\(version)-\(build).dmg")!,
                    length: 218_000_000, signature: "", minimumSystemVersion: "26.1", channel: nil)
            }
            let installation = BrowserSoftwareUpdateInstallation(
                bundleURL: URL(fileURLWithPath: "/Applications/Ode.app"), bundleIdentifier: "com.odebrowser.ode",
                version: "0.8.80", build: "202611021013", team: "TEAM",
                sessionVersions: [
                    BrowserSoftwareUpdateInstallation.sessionStorageVersionKey: 1,
                    BrowserSoftwareUpdateInstallation.sessionJournalVersionKey: 1,
                ],
                engineVersion: "155.0.8059.84")
            let rollback = BrowserSoftwareUpdateRollback(
                installation: installation, preferences: nil, feedURL: { nil }, allowedChannels: { [] })
            let plan =
                stage == "ready"
                ? BrowserSoftwareUpdateRollback.Plan(
                    release: releases[1],
                    stagedApp: FileManager.default.temporaryDirectory
                        .appendingPathComponent(UUID().uuidString, isDirectory: true)
                        .appendingPathComponent("Ode.app", isDirectory: true),
                    warnings: installation.warnings(
                        goingBackTo: ["OdeChromiumEngineVersion": "154.0.7999.12"], version: releases[1].version))
                : nil
            rollback.presentForReview(releases: releases, plan: plan)
            return show(BrowserEarlierVersionsSheet(rollback: rollback) {}, titled: "Earlier versions", width: 520)
        }
    }

#endif
