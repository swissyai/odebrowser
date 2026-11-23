#if ODE_CHROMIUM_HOST
    import AppKit
    import Foundation

    /// Periodically releases Chromium profiles for Spaces that have remained
    /// unshown with zero live Chromium pages and no in-flight downloads,
    /// extension activity, or profile operations past the idle grace period.
    @MainActor
    final class ChromiumIdleProfileReleaseController {
        // MARK: - Static Variables

        private static let checkInterval: Duration = .seconds(30)

        // MARK: - Variables

        private var schedule = BrowserIdleProfileReleaseSchedule()
        private var loop: Task<Void, Never>?

        // MARK: - Actions - Lifecycle

        func start() {
            guard loop == nil else { return }
            loop = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: Self.checkInterval, tolerance: .seconds(5))
                    guard !Task.isCancelled, let self else { return }
                    self.evaluate()
                }
            }
        }

        func stop() {
            loop?.cancel()
            loop = nil
        }

        func noteProfileLoaded(_ profileID: UUID) {
            schedule.noteLoaded(profileID)
            start()
        }

        func noteProfileReleased(_ profileID: UUID) {
            schedule.noteReleased(profileID)
            if schedule.trackedProfiles.isEmpty {
                stop()
            }
        }

        // MARK: - Actions - Evaluation

        func evaluate(at now: Date = .now) {
            guard let engineHost = ChromiumComposition.engineHost,
                let shell = ChromiumComposition.shell,
                let application = shell.application,
                !shell.isQuitting
            else { return }

            let core = application.browser.core
            let spaces = application.browser.spaceModels
            guard !spaces.isEmpty else { return }

            let openPools = ([application.pages] + application.windowCoordinator.openWindowPages).filter(\.isWindowOpen)

            var visitedHosts: Set<ObjectIdentifier> = []
            var liveChromiumProfileIDs: Set<UUID> = []
            var pendingSpaceIDs: Set<UUID> = []
            for pool in openPools {
                let host = pool.runtimeStore.host
                guard visitedHosts.insert(ObjectIdentifier(host)).inserted else { continue }
                for page in host.livePages where page.pageEngine.registration.kind == .chromium {
                    liveChromiumProfileIDs.insert(page.profileID)
                }
                pendingSpaceIDs.formUnion(host.spacesReleasingData)
                pendingSpaceIDs.formUnion(host.spacesDeletingData)
            }

            let spaceProfileByID = Dictionary(uniqueKeysWithValues: spaces.map { ($0.id, $0.profileID) })
            var shownProfileIDs = Set(openPools.compactMap { $0.browser.shownSpace?.profileID })
            if let quickProfiles = shell.windows?.quickWindowProfileIDs {
                shownProfileIDs.formUnion(quickProfiles)
            }
            for pageID in BrowserExtensionSidePanelHosts.activePageIDs {
                if let spaceID = core.state.pages[pageID]?.spaceID,
                    let profileID = spaceProfileByID[spaceID]
                {
                    shownProfileIDs.insert(profileID)
                }
            }

            // If a previously released Space is shown again while its sidebar
            // remained mounted, reload its extensions so toolbar icons return.
            for space in spaces
            where shownProfileIDs.contains(space.profileID)
                && ChromiumComposition.extensions.isProfileReleased(space.profileID)
                && (core.state.defaultEngineSupports(.extensions, inSpace: space.id)
                    || liveChromiumProfileIDs.contains(space.profileID))
            {
                ChromiumComposition.extensions.prepare(space.identity)
            }

            // Defer profile release while a transient child window or popover
            // (such as an extension action popup) is visible, since releasing a
            // profile resets Chromium's Space extension popup state.
            let hasVisiblePopover = NSApp.windows.contains { $0.isVisible && $0.parent != nil && !$0.isSheet }
            guard !hasVisiblePopover else { return }

            var activeWorkProfileIDs: Set<UUID> = []
            for download in core.state.downloads where download.phase.isLive {
                activeWorkProfileIDs.insert(download.profileID)
            }
            if let installation = ChromiumComposition.extensions.installation {
                activeWorkProfileIDs.insert(installation.space.profileID)
            }
            for install in core.state.extensionInstalls.values where !install.stage.hasEnded {
                if let profileID = spaceProfileByID[install.spaceID] {
                    activeWorkProfileIDs.insert(profileID)
                }
            }
            for spaceID in pendingSpaceIDs {
                if let profileID = spaceProfileByID[spaceID] {
                    activeWorkProfileIDs.insert(profileID)
                }
            }

            let hasGlobalPendingOperations = core.hasPendingProfileDataOperations
            var seenProfiles: Set<UUID> = []
            var states: [BrowserIdleProfileReleaseSchedule.ProfileState] = []
            for space in spaces {
                let profileID = space.profileID
                guard seenProfiles.insert(profileID).inserted else { continue }
                states.append(
                    BrowserIdleProfileReleaseSchedule.ProfileState(
                        profileID: profileID,
                        isShown: shownProfileIDs.contains(profileID),
                        hasLivePages: liveChromiumProfileIDs.contains(profileID),
                        hasActiveWork: hasGlobalPendingOperations || activeWorkProfileIDs.contains(profileID)))
            }

            let toRelease = schedule.profilesToRelease(
                among: states, at: now, efficiencyMode: BrowserEfficiencyModeMonitor.shared.isActive)
            if !toRelease.isEmpty {
                DiagnosticLog.pages.notice(
                    "Releasing idle Chromium profiles: \(toRelease.map(\.uuidString))")
                engineHost.disposePages([], windows: [], releaseProfiles: toRelease)
            }
            if schedule.trackedProfiles.isEmpty {
                stop()
            }
        }
    }
#endif
