import SwiftUI
import UserNotifications

/// The application's services, which the Mac shell runs for whichever
/// engine's product owns the process, and the window content every product
/// shows.
@MainActor
final class BrowserMacApplication {
    let hostedNotificationCenter: BrowserHostedWebNotificationSystemCenter
    let browser: BrowserStore
    let cloudSync: BrowserCloudSyncController
    /// Keeps the filter lists content blocking uses up to date.
    let filterLists: BrowserFilterListUpdater
    let onboardingProgress: BrowserOnboardingProgressStore
    let pages: BrowserPagePool
    let chrome: BrowserChromeState
    let transientBrowsing: BrowserTransientBrowsingCoordinator
    let windowCoordinator: BrowserMacWindowCoordinator
    let privateBrowser: BrowserStore
    let privatePages: BrowserPagePool
    let privateChrome: BrowserChromeState
    let privateTransientBrowsing: BrowserTransientBrowsingCoordinator
    let spaceAccess: BrowserSpaceAccessController
    /// The app's one passkey controller: pages refresh it and settings show it.
    let passkeyAccess: BrowserPasskeyAccessController
    /// Whether agents can reach Ode now: the agent service keeps it and
    /// settings show it.
    let agentEndpoint = BrowserAgentEndpointStatus()
    let shortcuts: BrowserShortcutStore
    let spaceSettingsPresentation: BrowserSpaceSettingsPresentationState
    let softwareUpdates: BrowserSoftwareUpdateService
    let sidebarWidgets: BrowserSidebarWidgetRuntime
    let pagePoolRegistry: BrowserPagePoolRegistry
    /// Asks the core whether the app may quit, and the person about downloads
    /// in progress.
    let quitPreparation: BrowserQuitPreparation
    /// Whether the private window may close when the person asks: closing it
    /// ends private browsing, so the core asks every page it hosts, its Quick
    /// Windows' too.
    let privateWindowCloseGate: BrowserWindowCloseGate
    /// Answers the core's questions about every engine's downloads: where each
    /// file goes, and whether to keep one its engine warned about.
    let downloadPrompts: BrowserDownloadPrompts
    /// Confirms each download that finishes while the app is running.
    let downloadNotices: BrowserDownloadNotices
    /// Offers a switch to another engine for protected video, and a way back.
    let engineMoveNotices: BrowserEngineMoveNotices
    /// Follows the system's memory pressure for every window's pages; nil in
    /// an isolated launch, which leaves its pages alone.
    let memoryPressure: BrowserMemoryPressureMonitor?
    /// The media every page plays or paused, which the sidebar's player and
    /// Back to Playing Tab follow.
    let mediaSessions: BrowserMediaSessionStore
    /// Tells the core what pages played for long enough to go back to.
    let playbackMemory: BrowserMediaPlaybackMemory
    /// Which of Getting Started's everyday moves the person has made.
    let gettingStartedMoves: BrowserGettingStartedMoves
    let systemNowPlaying: BrowserSystemNowPlayingCoordinator?
    /// Finds the icons of kept tabs no page has loaded; nil where nothing is
    /// kept, such as a test.
    let tabIconBackfill: BrowserTabIconBackfill?
    let startupBehavior: StartupBehavior
    /// This launch runs in safe mode: every window opens on its start page,
    /// sync waits and a banner offers the way back. Nil for a normal launch.
    let safeMode: BrowserSafeMode?
    /// The launch before ended without a quit the person asked for: every
    /// window opens on its start page, and no page loads until it is opened,
    /// since the page that was showing may be what stopped it.
    let pagesWaitAfterUncleanExit: Bool
    /// The copy of the session a launch held back after the session lost
    /// more than half of its Spaces or tabs, until the person answers; nil
    /// when the launch keeps no session on disk.
    let heldCopy: BrowserHeldCopy?
    /// The crash and hang reports kept beside the session; nil when the
    /// launch keeps no session on disk.
    let crashReports: BrowserCrashReports?
    /// The open-format exports of the workspace kept in the folder the
    /// person chose. An isolated launch keeps its folder beside its session
    /// and never exports on its own.
    let automaticExport: BrowserAutomaticExport
    /// The window that opens on `startupBehavior`: the frontmost of the
    /// windows the launch opened. Every other window opens on the tab it left.
    var startupWindowID = BrowserMacWindowRequest.initial.id
    let presentsInstalledApplicationUI: Bool
    /// Whether a tool started Ode in the background, so the launch's
    /// windows open without taking focus.
    let launchesInBackground: Bool
    /// The launch flags as the core reads them.
    let launchEnvironment: LaunchEnvironment
    /// The view an engine anchors its popups to behind Site Controls.
    let siteControlAnchor: BrowserSiteControlAnchor?

    /// The browser windows, frontmost first, by the identity each has in the
    /// core: the order AppKit stacks them in, then any it leaves out, such as
    /// a minimized one. The core's window decisions read them in this order.
    var stackedWindowIDs: [UUID] {
        let pools = [privatePages] + windowCoordinator.openWindowPages
        let windows = pools.compactMap { pool in pool.presentationWindow.map { (window: $0, id: pool.windowID) } }
        let stacked = NSApp.orderedWindows.compactMap { window in windows.first { $0.window === window }?.id }
        return stacked + windows.map(\.id).filter { !stacked.contains($0) }
    }

    /// - Parameters:
    ///   - defaultEngine: The engine new pages open on; nil makes it WebKit,
    ///     which every composition registers.
    ///   - siteControlAnchor: A view an engine anchors its popups to behind
    ///     each window's Site Controls button.
    ///   - reviewPersistenceID: The isolated store a review build of this
    ///     composition keeps, so each engine's review app has its own. A test
    ///     run the review build hosts keeps nothing, as in every other host.
    ///   - launch: The facts the shell resolved before the application, such
    ///     as its session directory and the updater it started; a launch
    ///     without them resolves its own, which keep no launch record.
    private struct LaunchServices {
        let legacyDevice: BrowserLegacyDeviceDefaults
        let spaceAccess: BrowserSpaceAccessController
        let passkeyAccess: BrowserPasskeyAccessController
        let permissionCenter: BrowserSitePermissionCenter
        let hostedNotificationCenter: BrowserHostedWebNotificationSystemCenter
        let sidebarDefaults: UserDefaults?
        let tabStateArchive: (any BrowserTabStateArchiving)?
        let mediaSessions: BrowserMediaSessionStore
        let playbackMemory: BrowserMediaPlaybackMemory
        let systemNowPlaying: BrowserSystemNowPlayingCoordinator?
        let softwareUpdates: BrowserSoftwareUpdateService
        let sidebarWidgets: BrowserSidebarWidgetRuntime
        let transientBrowsing: BrowserTransientBrowsingCoordinator
        let privateTransientBrowsing: BrowserTransientBrowsingCoordinator
    }

    private struct LaunchAuxiliary {
        let tabIconBackfill: BrowserTabIconBackfill?
        let shortcuts: BrowserShortcutStore
        let gettingStartedMoves: BrowserGettingStartedMoves
        let quitPreparation: BrowserQuitPreparation
        let privateWindowCloseGate: BrowserWindowCloseGate
        let downloadNotices: BrowserDownloadNotices
        let engineMoveNotices: BrowserEngineMoveNotices
        let downloadPrompts: BrowserDownloadPrompts
        let heldCopy: BrowserHeldCopy?
        let crashReports: BrowserCrashReports?
        let automaticExport: BrowserAutomaticExport
    }

    private struct LaunchUI {
        let onboardingProgress: BrowserOnboardingProgressStore
        let startupBehavior: StartupBehavior
        let chrome: BrowserChromeState
        let windowCoordinator: BrowserMacWindowCoordinator
        let privateChrome: BrowserChromeState
        let filterLists: BrowserFilterListUpdater
        let spaceSettingsPresentation: BrowserSpaceSettingsPresentationState
    }

    init(
        defaultEngine: (any NativeEngineBinding)? = nil,
        siteControlAnchor: BrowserSiteControlAnchor? = nil,
        reviewPersistenceID: String = "core-native-ui-review",
        launch: BrowserMacLaunchContext? = nil
    ) throws {
        self.siteControlAnchor = siteControlAnchor
        let launch = Self.prepare(launch, reviewPersistenceID: reviewPersistenceID)
        let launchEnvironment = launch.environment
        let usesIsolatedLaunch = launchEnvironment.requiresIsolation
        let usesEphemeralProfileStorage = launchEnvironment.usesEphemeralProfileStorage
        BrowserMacWebTextAssistancePreference.configure()
        BrowserWebKitFeatureFlagStore.configureForLaunch(usesIsolatedLaunch: usesIsolatedLaunch)
        let utilityDefaults: UserDefaults? = usesIsolatedLaunch ? nil : .standard
        presentsInstalledApplicationUI = launchEnvironment.presentsInstalledApplicationUI
        launchesInBackground = launchEnvironment.launchesInBackground
        if !usesIsolatedLaunch { BrowserOnboardingLegacyDraftCleanup.clear() }

        let legacyDevice = BrowserLegacyDeviceDefaults.read(for: launchEnvironment)
        let core = try BrowserStore.launchCore(sessionDirectory: launch.sessionDirectoryResult)
        let cloudSync = Self.configureCore(
            core, defaultEngine: defaultEngine, legacyLinkPreferences: legacyDevice.linkPreferences,
            usesIsolatedLaunch: usesIsolatedLaunch, usesEphemeralProfileStorage: usesEphemeralProfileStorage)
        let browser = try BrowserStore.production(core: core, launchEnvironment: launchEnvironment)
        let privateBrowser = BrowserStore.privateBrowsing(core: core)
        let services = Self.makeLaunchServices(
            core: core, browser: browser, privateBrowser: privateBrowser, legacyDevice: legacyDevice,
            launch: launch, launchEnvironment: launchEnvironment, utilityDefaults: utilityDefaults,
            presentsInstalledApplicationUI: presentsInstalledApplicationUI)
        let pages = Self.makeStandardPagePool(
            browser: browser, usesEphemeralWebsiteDataStores: usesEphemeralProfileStorage, services: services)
        let privatePages = Self.makePrivatePagePool(privateBrowser: privateBrowser, services: services)
        let pagePoolRegistry = BrowserPagePoolRegistry(primary: pages, spaceAccess: services.spaceAccess)
        let auxiliary = Self.makeLaunchAuxiliary(
            core: core, browser: browser, privateBrowser: privateBrowser, services: services,
            launch: launch, launchEnvironment: launchEnvironment, pagePoolRegistry: pagePoolRegistry)
        let ui = Self.makeLaunchUI(
            core: core, browser: browser, privateBrowser: privateBrowser, pages: pages, privatePages: privatePages,
            legacyDevice: legacyDevice, launch: launch, launchEnvironment: launchEnvironment,
            services: services, utilityDefaults: utilityDefaults)

        self.browser = browser
        self.cloudSync = cloudSync
        self.privateBrowser = privateBrowser
        self.hostedNotificationCenter = services.hostedNotificationCenter
        self.transientBrowsing = services.transientBrowsing
        self.privateTransientBrowsing = services.privateTransientBrowsing
        self.spaceAccess = services.spaceAccess
        self.passkeyAccess = services.passkeyAccess
        self.onboardingProgress = ui.onboardingProgress
        self.startupBehavior = ui.startupBehavior
        self.spaceSettingsPresentation = ui.spaceSettingsPresentation
        self.filterLists = ui.filterLists
        self.chrome = ui.chrome
        self.windowCoordinator = ui.windowCoordinator
        self.privateChrome = ui.privateChrome
        self.softwareUpdates = services.softwareUpdates
        self.sidebarWidgets = services.sidebarWidgets
        self.pages = pages
        self.privatePages = privatePages
        self.pagePoolRegistry = pagePoolRegistry
        self.mediaSessions = services.mediaSessions
        self.playbackMemory = services.playbackMemory
        self.systemNowPlaying = services.systemNowPlaying
        self.safeMode = launch.safeMode
        self.pagesWaitAfterUncleanExit = launch.pagesWaitAfterUncleanExit
        self.tabIconBackfill = auxiliary.tabIconBackfill
        self.shortcuts = auxiliary.shortcuts
        self.gettingStartedMoves = auxiliary.gettingStartedMoves
        self.quitPreparation = auxiliary.quitPreparation
        self.privateWindowCloseGate = auxiliary.privateWindowCloseGate
        self.downloadNotices = auxiliary.downloadNotices
        self.engineMoveNotices = auxiliary.engineMoveNotices
        self.downloadPrompts = auxiliary.downloadPrompts
        self.heldCopy = auxiliary.heldCopy
        self.crashReports = auxiliary.crashReports
        self.automaticExport = auxiliary.automaticExport
        self.launchEnvironment = launchEnvironment.coreEnvironment
        memoryPressure =
            usesIsolatedLaunch
            ? nil : BrowserMemoryPressureMonitor(core: core) { [pagePoolRegistry] in pagePoolRegistry.livePools }
        browser.family.configureSpaceDataCleanup(pagePoolRegistry, from: browser)
        memoryPressure?.start()
    }

    private static func makeLaunchUI(
        core: OdeCore,
        browser: BrowserStore,
        privateBrowser: BrowserStore,
        pages: BrowserPagePool,
        privatePages: BrowserPagePool,
        legacyDevice: BrowserLegacyDeviceDefaults,
        launch: BrowserMacLaunchContext,
        launchEnvironment: BrowserLaunchEnvironment,
        services: LaunchServices,
        utilityDefaults: UserDefaults?
    ) -> LaunchUI {
        browser.tabLinkProvider = pages
        privateBrowser.tabLinkProvider = privatePages
        browser.tabCopying = pages
        privateBrowser.tabCopying = privatePages
        let windowLayouts = BrowserWindowLayouts(defaults: services.sidebarDefaults)
        core.send(AdoptSetupCompletion(completed: legacyDevice.setupCompleted), orLog: .launch)
        windowLayouts.adoptLegacyRecords(into: core)
        browser.sweepAtLaunch()
        let onboardingProgress = BrowserOnboardingProgressStore(
            core: core, environment: launchEnvironment.coreEnvironment,
            forcesSetup: launchEnvironment.forcesMacOnboardingSetup)
        let startupBehavior = launch.startupBehavior {
            BrowserMacHarness.storedStartup(of: browser) ?? browser.startupBehavior(for: launchEnvironment)
        }
        let initialLayout = windowLayouts.layout(for: BrowserMacWindowRequest.initial.id)
        let chrome = BrowserChromeState(
            sidebarIsPresented: initialLayout?.sidebarIsPresented ?? true,
            utilityPresentation: BrowserUtilityPresentationState(defaults: utilityDefaults))
        let windowCoordinator = BrowserMacWindowCoordinator(
            browser: browser, pages: pages, spaceAccess: services.spaceAccess, windowLayouts: windowLayouts,
            utilityDefaults: utilityDefaults)
        return LaunchUI(
            onboardingProgress: onboardingProgress,
            startupBehavior: startupBehavior,
            chrome: chrome,
            windowCoordinator: windowCoordinator,
            privateChrome: BrowserChromeState(utilityPresentation: BrowserUtilityPresentationState(defaults: nil)),
            filterLists: BrowserFilterListUpdater(core: core),
            spaceSettingsPresentation: BrowserSpaceSettingsPresentationState())
    }

    private static func makeLaunchServices(
        core: OdeCore,
        browser: BrowserStore,
        privateBrowser: BrowserStore,
        legacyDevice: BrowserLegacyDeviceDefaults,
        launch: BrowserMacLaunchContext,
        launchEnvironment: BrowserLaunchEnvironment,
        utilityDefaults: UserDefaults?,
        presentsInstalledApplicationUI: Bool
    ) -> LaunchServices {
        BrowserSearchCatalog.restore(into: core)
        BrowserMeasurementSystem.restore(into: core)
        BrowserAppPreferenceStore.shared.bind(to: browser, legacy: LegacyAppPreferences.read(for: launchEnvironment))
        BrowserAppPreferenceStore.shared.reconcileWebKitSpellChecking()
        let spaceAccess = BrowserSpaceAccessController()
        spaceAccess.announce = { message in
            BrowserNoticeCenter.shared.post(BrowserNotice(message: message, systemImage: "lock.fill"))
        }
        browser.attachSpaceAccess(spaceAccess)
        privateBrowser.attachSpaceAccess(spaceAccess)
        let permissionCenter = BrowserSitePermissionCenter(core: core)
        permissionCenter.adoptLegacyRecords(legacyDevice.sitePermissions)
        let sidebarDefaults: UserDefaults? =
            if launchEnvironment.requiresIsolation, let isolationID = launchEnvironment.persistentIsolationID {
                UserDefaults(suiteName: BrowserLaunchEnvironment.isolatedDefaultsSuiteName(isolationID: isolationID))
            } else { utilityDefaults }
        let mediaSessions = BrowserMediaSessionStore()
        let playbackMemory = makePlaybackMemory(
            browser: browser, privateBrowser: privateBrowser, core: core, mediaSessions: mediaSessions)
        let systemNowPlaying =
            presentsInstalledApplicationUI && !BrowserMacHarness.isRunning
            ? BrowserSystemNowPlayingCoordinator(store: mediaSessions) : nil
        systemNowPlaying?.start()
        let softwareUpdates = makeSoftwareUpdates(
            launch: launch, environment: launchEnvironment, core: core, mediaSessions: mediaSessions)
        let sidebarWidgets = BrowserSidebarWidgetRuntime(
            registrations: [.softwareUpdate, .nowPlaying],
            sources: [softwareUpdates.widgetSource, mediaSessions],
            preferences: BrowserSidebarWidgetPreferenceStore.launch(environment: launchEnvironment))
        if launchEnvironment.presentsShowcaseSession, let profileID = browser.shownSpace?.profileID {
            core.addShowcaseDownloads(profileID: profileID)
        }
        return LaunchServices(
            legacyDevice: legacyDevice, spaceAccess: spaceAccess,
            passkeyAccess: BrowserPasskeyAccessController(core: core),
            permissionCenter: permissionCenter, hostedNotificationCenter: BrowserHostedWebNotificationSystemCenter(),
            sidebarDefaults: sidebarDefaults, tabStateArchive: BrowserTabStateArchive.forLaunch(launchEnvironment),
            mediaSessions: mediaSessions, playbackMemory: playbackMemory, systemNowPlaying: systemNowPlaying,
            softwareUpdates: softwareUpdates, sidebarWidgets: sidebarWidgets,
            transientBrowsing: BrowserTransientBrowsingCoordinator(),
            privateTransientBrowsing: BrowserTransientBrowsingCoordinator())
    }

    private static func makeLaunchAuxiliary(
        core: OdeCore,
        browser: BrowserStore,
        privateBrowser: BrowserStore,
        services: LaunchServices,
        launch: BrowserMacLaunchContext,
        launchEnvironment: BrowserLaunchEnvironment,
        pagePoolRegistry: BrowserPagePoolRegistry
    ) -> LaunchAuxiliary {
        let tabIconBackfill = BrowserTabIconBackfill.forLaunch(browser, environment: launchEnvironment)
        tabIconBackfill?.start()
        let shortcuts = BrowserShortcutStore(core: core, legacyOverrides: services.legacyDevice.shortcuts)
        if let layout = BrowserShortcutKeyboardLayout.current { shortcuts.adoptShiftedDigits(layout.shiftedDigits) }
        let gettingStartedMoves = BrowserGettingStartedMoves(defaults: services.sidebarDefaults)
        BrowserGettingStartedMoves.current = gettingStartedMoves
        services.playbackMemory.enginePlays = { [weak pagePoolRegistry] owner in
            pagePoolRegistry?.livePools.lazy.compactMap { $0.residentPage(matching: owner) }.first
                .map { $0.enginePage.mediaActivity.contains(.playing) }
        }
        let downloadDialogs = BrowserDialogPresenter()
        let downloadPrompts = BrowserDownloadPrompts(core: core) { asked, dismissal in
            let spaceName = asked.spaceID.flatMap {
                browser.spaceModel($0)?.settings.name ?? privateBrowser.spaceModel($0)?.settings.name
            }
            return await downloadDialogs.approveDownload(asked, spaceName: spaceName, dismissal: dismissal)
        }
        let automaticExport = makeAutomaticExport(
            browser: browser, spaceAccess: services.spaceAccess, defaults: services.sidebarDefaults,
            usesIsolatedLaunch: launchEnvironment.requiresIsolation, sessionDirectory: launch.sessionDirectory)
        if !launchEnvironment.requiresIsolation { automaticExport.start() }
        return LaunchAuxiliary(
            tabIconBackfill: tabIconBackfill, shortcuts: shortcuts, gettingStartedMoves: gettingStartedMoves,
            quitPreparation: BrowserQuitPreparation(core: core) {
                browser.family.activeSpaceDeletions.union(privateBrowser.family.activeSpaceDeletions)
            },
            privateWindowCloseGate: BrowserWindowCloseGate(core: core) { [windowID = privateBrowser.windowID] in
                PrepareToCloseWindows(requestID: UUID(), windowIDs: [windowID])
            },
            downloadNotices: BrowserDownloadNotices(core: core, access: services.spaceAccess),
            engineMoveNotices: BrowserEngineMoveNotices(core: core), downloadPrompts: downloadPrompts,
            heldCopy: launch.sessionDirectory.map { directory in
                BrowserHeldCopy(directory: directory) { core.send(KeepCurrentSession(), orLog: .launch) }
            },
            crashReports: launch.sessionDirectory.map { BrowserCrashReports(sessionDirectory: $0) },
            automaticExport: automaticExport)
    }

    private static func configureCore(
        _ core: OdeCore,
        defaultEngine: (any NativeEngineBinding)?,
        legacyLinkPreferences: LinkPreferences,
        usesIsolatedLaunch: Bool,
        usesEphemeralProfileStorage: Bool
    ) -> BrowserCloudSyncController {
        core.engines.register(
            WebKitEngineBinding(keepsProfilesInMemory: usesEphemeralProfileStorage), isDefault: defaultEngine == nil)
        if let defaultEngine { core.engines.register(defaultEngine, isDefault: true) }
        BrowserLinkPreferenceStore.adopt(legacyLinkPreferences, into: core)
        let cloudSync =
            usesIsolatedLaunch
            ? BrowserCloudSyncController.isolated(core: core)
            : BrowserCloudSyncController(core: core)
        core.syncJournalChangeHandler = { [weak cloudSync] in
            Task { await cloudSync?.localChangesDidStage() }
        }
        return cloudSync
    }

    private static func makePlaybackMemory(
        browser: BrowserStore,
        privateBrowser: BrowserStore,
        core: OdeCore,
        mediaSessions: BrowserMediaSessionStore
    ) -> BrowserMediaPlaybackMemory {
        let playbackMemory = BrowserMediaPlaybackMemory(
            workspace: { [weak browser, weak privateBrowser] owner in
                guard let browser, let space = browser.spaceModel(owner.spaceID),
                    space.tabs.models.contains(where: { $0.id == owner.tabID }),
                    privateBrowser?.spaceModel(owner.spaceID) == nil
                else { return nil }
                return browser.family.workspaceID
            },
            remember: { core.send($0, orLog: .history) }
        )
        playbackMemory.start(following: mediaSessions)
        return playbackMemory
    }

    private static func makeSoftwareUpdates(
        launch: BrowserMacLaunchContext,
        environment: BrowserLaunchEnvironment,
        core: OdeCore,
        mediaSessions: BrowserMediaSessionStore
    ) -> BrowserSoftwareUpdateService {
        let softwareUpdates = launch.softwareUpdates ?? BrowserSoftwareUpdateService.forLaunch(environment)
        softwareUpdates.idleRestart.blockers = [
            { [weak core] in core?.state.downloads.contains { $0.phase.isLive } == true },
            { [weak mediaSessions] in
                mediaSessions?.sessions.contains { $0.playbackState == .playing || $0.isAudible } == true
            },
        ]
        return softwareUpdates
    }

    private static func makeStandardPagePool(
        browser: BrowserStore,
        usesEphemeralWebsiteDataStores: Bool,
        services: LaunchServices
    ) -> BrowserPagePool {
        BrowserPagePool(
            browser: browser,
            usesEphemeralWebsiteDataStores: usesEphemeralWebsiteDataStores,
            permissionCenter: services.permissionCenter,
            hostedNotificationCenter: services.hostedNotificationCenter,
            mediaSessionStore: services.mediaSessions,
            passkeyAccess: services.passkeyAccess,
            loadHTTPAuthenticationCredential: { protectionSpace, spaceID in
                try await browser.httpAuthenticationCredential(for: protectionSpace, in: spaceID)
            },
            saveHTTPAuthenticationCredential: { request, spaceID in
                try await browser.saveHTTPAuthenticationCredential(
                    username: request.username,
                    password: request.password,
                    protectionSpace: request.protectionSpace,
                    in: spaceID,
                    replacing: request.replacing
                )
            },
            tabStateArchive: services.tabStateArchive,
            openModifiedLink: { url, spaceID, selecting, opener in
                browser.openModifiedLink(url, in: spaceID, selecting: selecting, openedFrom: opener)
            },
            openPeek: { [weak transient = services.transientBrowsing] request in transient?.presentPeek(request) },
            handleLinkDrag: { [weak transient = services.transientBrowsing] in transient?.handleLinkDrag($0) },
            splitLinkHost: browser.splitLinkHost,
            linkDestinationHost: BrowserLinkDestinationHost(browser: browser, spaceAccess: services.spaceAccess),
            activateHostedNotificationSource: { spaceID, tabID in
                browser.selectSpace(spaceID)
                browser.selectTab(tabID)
            }
        )
    }

    private static func makePrivatePagePool(
        privateBrowser: BrowserStore,
        services: LaunchServices
    ) -> BrowserPagePool {
        BrowserPagePool(
            browser: privateBrowser,
            browsingMode: .privateBrowsing,
            permissionCenter: services.permissionCenter,
            passkeyAccess: services.passkeyAccess,
            openModifiedLink: { url, spaceID, selecting, opener in
                privateBrowser.openModifiedLink(url, in: spaceID, selecting: selecting, openedFrom: opener)
            },
            openPeek: { [weak transient = services.privateTransientBrowsing] request in
                transient?.presentPeek(request)
            },
            handleLinkDrag: { [weak transient = services.privateTransientBrowsing] in
                transient?.handleLinkDrag($0)
            },
            splitLinkHost: privateBrowser.splitLinkHost,
            linkDestinationHost: BrowserLinkDestinationHost(
                browser: privateBrowser, spaceAccess: services.spaceAccess)
        )
    }

    private static func makeAutomaticExport(
        browser: BrowserStore,
        spaceAccess: BrowserSpaceAccessController,
        defaults: UserDefaults?,
        usesIsolatedLaunch: Bool,
        sessionDirectory: URL?
    ) -> BrowserAutomaticExport {
        let baseDirectory = sessionDirectory ?? FileManager.default.temporaryDirectory
        return BrowserAutomaticExport(
            browser: browser,
            spaceAccess: spaceAccess,
            defaults: defaults,
            defaultFolder: usesIsolatedLaunch
                ? baseDirectory.appendingPathComponent("Ode Export", isDirectory: true)
                : BrowserAutomaticExport.documentsFolder,
            backupFolder: usesIsolatedLaunch
                ? baseDirectory.appendingPathComponent("FolderSyncBackups", isDirectory: true)
                : BrowserAutomaticExport.defaultBackupFolder
        )
    }

    /// Isolates a review build's launch before anything reads the launch's
    /// environment: the shell's launch record and updater, then the
    /// application. Naming the review's isolation under a test run would open
    /// the review app's own session, credentials and website data stores.
    static func prepareLaunchEnvironment(reviewPersistenceID: String = "core-native-ui-review") {
        #if ODE_REVIEW_BUILD
            if !BrowserLaunchEnvironment.current.isXCTestRuntime {
                setenv("ODE_ISOLATED_SESSION", "1", 1)
                setenv("ODE_ISOLATED_PERSISTENCE_ID", reviewPersistenceID, 0)
            }
        #endif
    }

    /// The facts the shell resolved for this launch or, for a launch without
    /// them, its own, resolved once the launch environment is prepared.
    private static func prepare(
        _ launch: BrowserMacLaunchContext?, reviewPersistenceID: String
    ) -> BrowserMacLaunchContext {
        prepareLaunchEnvironment(reviewPersistenceID: reviewPersistenceID)
        return launch ?? BrowserMacLaunchContext()
    }

    func settingsTabContent(
        browser: BrowserStore, pages: BrowserPagePool,
        presentation: BrowserSpaceSettingsPresentationState? = nil
    ) -> BrowserSettingsTabContent {
        BrowserSettingsTabContent { [self] runtime in
            BrowserSettingsView(
                browser: browser.profileSettingsBrowser, pages: pages, cloudSync: cloudSync,
                spaceAccess: spaceAccess, dataDeleter: pagePoolRegistry, shortcuts: shortcuts,
                spaceSettingsPresentation: presentation ?? spaceSettingsPresentation,
                usesLiveSidebar: !browser.isTemporaryWorkspace,
                tabState: runtime.model(BrowserSettingsTabState.self) { BrowserSettingsTabState() },
                tabAssignment: runtime.assignment
            )
        }
    }

    /// What the browser window `model` shows.
    func browserWindowContent(_ model: BrowserMacWindowModel) -> some View {
        BrowserMacWindowScene(
            model: model, coordinator: windowCoordinator,
            pagePoolRegistry: pagePoolRegistry, spaceAccess: spaceAccess,
            spaceSettingsPresentation: spaceSettingsPresentation,
            startupBehavior: safeMode != nil || pagesWaitAfterUncleanExit
                ? .showStartPage : model.id == startupWindowID ? startupBehavior : .lastActiveTab,
            shortcuts: shortcuts, sidebarWidgets: sidebarWidgets, softwareUpdates: softwareUpdates
        )
        .overlay(alignment: .bottom) {
            VStack(spacing: OdeSpacing.small) {
                if let crashReports {
                    BrowserCrashReportNotice(reports: crashReports) { [weak self] in
                        self?.openReportSettings(in: model.id)
                    }
                }
                if let heldCopy { BrowserMissingTabsBanner(heldCopy: heldCopy) }
                if let safeMode {
                    BrowserSafeModeBanner(safeMode: safeMode, restartNormally: BrowserMacRelaunch.relaunchAfterQuit)
                }
            }
            .padding(.horizontal, OdeSpacing.large)
            .padding(.bottom, OdeSpacing.large)
        }
        .environment(
            \.browserSettingsTabContent,
            settingsTabContent(
                browser: model.browser, pages: model.pages, presentation: model.spaceSettingsPresentation)
        )
        .environment(softwareUpdates)
        .environment(crashReports)
        .environment(passkeyAccess)
        .environment(agentEndpoint)
        .environment(browser.core)
        .environment(browser.core.engines)
        .environment(\.browserSidebarWidgetRuntime, sidebarWidgets)
        .environment(\.browserSiteControlAnchor, siteControlAnchor)
        .environment(\.filterListUpdater, filterLists)
        .environment(\.browserSpaceDataDeleter, pagePoolRegistry)
        .environment(gettingStartedMoves)
        .modifier(BrowserGettingStartedMoveObserver(model: model, moves: gettingStartedMoves))
        .modifier(BrowserWalkthroughPresentation(model: model))
        #if DEBUG || ODE_REVIEW_BUILD
            .modifier(BrowserMacHarnessActiveAppearanceModifier())
        #endif
        .modifier(BrowserSoftwareUpdateDetailsPresentation(softwareUpdates: softwareUpdates))
    }

    var privateWindowContent: some View {
        BrowserRootView(
            browser: privateBrowser,
            pages: privatePages,
            chrome: privateChrome,
            transientBrowsing: privateTransientBrowsing,
            startupBehavior: .lastActiveTab,
            shortcuts: shortcuts
        )
        .modifier(BrowserChromeAppearancePersistence())
        .environment(softwareUpdates)
        .environment(crashReports)
        .environment(passkeyAccess)
        .environment(agentEndpoint)
        .environment(privateBrowser.core)
        .environment(privateBrowser.core.engines)
        .environment(
            \.browserSidebarWidgetRuntime,
            sidebarWidgets
        )
        .frame(
            minWidth: BrowserMacWindowKind.browserMinimumContentSize.width,
            minHeight: BrowserMacWindowKind.browserMinimumContentSize.height
        )
        .preferredColorScheme(.dark)
        .environment(
            \.browserSettingsTabContent, settingsTabContent(browser: privateBrowser, pages: privatePages)
        )
        .environment(\.browserSiteControlAnchor, siteControlAnchor)
        .environment(\.filterListUpdater, filterLists)
        .modifier(BrowserSoftwareUpdateDetailsPresentation(softwareUpdates: softwareUpdates))
        .background(
            BrowserMacWindowAttachment(
                attach: { window in
                    self.privatePages.bindNativeWindow(window)
                    self.privatePages.setWindowFocused(window.isKeyWindow)
                },
                focusChanged: { self.privatePages.setWindowFocused($0) },
                close: {
                    self.privatePages.setWindowFocused(false)
                    self.privatePages.bindNativeWindow(nil)
                }
            )
        )
    }

    /// Keeps the browser windows open now, as AppKit stacks them, for the
    /// next launch to reopen. Sent once a quit is allowed, before any window
    /// closes as the app goes; the core saves them before it returns.
    func rememberWindowsForLaunch() {
        browser.core.send(RememberWindowsForLaunch(windowIDs: stackedWindowIDs), orLog: .windows)
    }

    /// Keeps the session as it is now as a copy named for the version an
    /// update waiting for this quit installs, so the session from before the
    /// update can be restored after it. Nothing waits, nothing is kept.
    func keepCopyBeforeUpdate() {
        guard let version = softwareUpdates.model.versionInstallingAtQuit else { return }
        do {
            _ = try browser.core.send(KeepCopyBeforeUpdate(version: version))
        } catch {
            DiagnosticLog.launch.notice("No copy was kept before updating: \(DiagnosticLog.describe(error))")
        }
    }

    func closePrivateBrowsingWindow() {
        privatePages.closePrivateBrowsingSession(
            privateBrowser.spaceModels.map(BrowserSpaceRuntimeAssignment.init(space:)))
        privateBrowser.resetPrivateBrowsingSession()
        privateChrome.dismissCommandPalette()
        privateTransientBrowsing.dismissPeek()
    }

}
