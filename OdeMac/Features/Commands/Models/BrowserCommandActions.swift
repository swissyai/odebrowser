import AppKit
import SwiftUI

/// Every command Ode's Mac shell can run, as ordinary methods on a value.
///
/// The menu bar used to own these bodies privately, which meant the command
/// palette could only have reached them by copying them. Naming them here — the
/// same shape `MobileBrowserCommandController` already has on iOS — lets the
/// menu bar and the launcher run one implementation.
@MainActor
struct BrowserCommandActions: BrowserNumberedSelectionPerformer {
    let browser: BrowserStore
    let pages: BrowserPagePool
    let chrome: BrowserChromeState
    /// The shell's windows, which the window commands open; nil where no
    /// window can open, such as outside a shell window.
    let windows: BrowserMacWindows?
    var spaceAccess = BrowserSpaceAccessController()
    /// The window a Quick Window should hand its result back to, when the
    /// command was issued from a focused browser window.
    var targetWindowID: UUID?
    /// The page a Quick Window in front shows, which the page commands act on
    /// in place of the browser window's; nil in a browser window.
    var quickWindowPage: BrowserPage?
    /// Which way the cards are laid out, for the commands that name a side of
    /// the screen. Only the split-card moves read it; see
    /// `BrowserSplitCardMoveDirection`.
    var layoutDirection: LayoutDirection = .leftToRight

    /// The commands the launcher offers on macOS: every one the core offers
    /// in the palette, in the core's order, since this shell performs each.
    static let paletteCommands = ShortcutCommand.all.filter(\.offersInPalette)

    /// The palette's commands and actions in this window. Its settings
    /// pages, and the pages of the current Space's settings, open through
    /// `openSettings` and `openSpaceSettings`, which the window's Settings
    /// presentation owns; the application's actions run as their menu items
    /// do.
    func paletteRegistry(
        shortcuts: BrowserShortcutStore?,
        openSettings: ((String) -> Bool)? = nil,
        openSpaceSettings: ((String) -> Bool)? = nil
    ) -> BrowserCommandPaletteCommandRegistry {
        if browser.workspaceModel?.kind.isPractice == true {
            return BrowserCommandPaletteCommandRegistry(
                commands: [.newTab, .previousSpace, .nextSpace],
                shortcut: { shortcuts?.shortcut(for: $0) }, dispatch: performFromPalette,
                canPerform: canPerform, switchSpace: selectSpace)
        }
        return BrowserCommandPaletteCommandRegistry(
            commands: Self.paletteCommands.filter(isListedInPalette),
            supportedCommands: ShortcutCommand.all,
            settingsPages: openSettings == nil ? [] : BrowserSettingsDestination.palettePages,
            shortcut: { shortcuts?.shortcut(for: $0) },
            dispatch: performFromPalette,
            canPerform: canPerform,
            openSettings: openSettings,
            spaceSettingsPages: BrowserSpaceSettingsTab.all.map(\.name),
            openSpaceSettings: openSpaceSettings,
            applicationActions: BrowserMacApplicationAction.all.map(\.name),
            runApplicationAction: BrowserMacApplicationAction.runFromMenu,
            switchSpace: selectSpace,
            reopenArchivedTab: reopenArchivedTab,
            openAddressInSpace: openAddressInSpace,
            didRestoreTabSet: didRestoreTabSet,
            didArchiveTabSet: didArchiveTabSet,
            extractPage: extractPage(format:focus:),
            copy: copy,
            copyInline: copyInline,
            didGoSomewhere: { [chrome] in chrome.walkthrough?.wentSomewhereFromCommandBar() },
            currentTitle: menuTitle(of:)
        )
    }

    /// Native commands may replace the Command Bar themselves. Their old
    /// palette must not dismiss that replacement after dispatch returns.
    private func performFromPalette(_ command: ShortcutCommand) -> BrowserCommandPaletteCommandRegistry.Result {
        guard canPerform(command), let action = BrowserMacCommand.of(command) else { return .unsupported }
        perform(command)
        return action.managesPalette ? .performedManagingPresentation : .performed
    }

    /// Reopens the archived tab `id` in the Space it left, and shows it.
    func reopenArchivedTab(_ id: UUID) {
        browser.restoreArchivedTab(id)
        pages.select()
    }

    /// Opens `url` in explicit unlocked Space `spaceID`, switching to that
    /// Space and loading the page without disturbing the current Space's tab.
    func openAddressInSpace(_ url: URL, spaceID: UUID) -> Bool {
        guard browser.openAddress(url, in: spaceID) else { return false }
        pages.select()
        pages.load(url)
        return true
    }

    /// Selects the restored tab and offers a reversible Undo notice.
    func didRestoreTabSet(in spaceID: UUID, undoTabIDs: [UUID], count: Int) {
        pages.select()
        chrome.showNotice(
            .restoredTabs(count: count) { [browser, pages] in
                guard browser.selectedSpaceID == spaceID, browser.archiveTabs(undoTabIDs, in: spaceID) else { return }
                pages.reconcile()
                pages.select()
            })
    }

    /// Reconciles pages after archiving unrelated tabs and offers a reversible
    /// Undo notice that restores the exact archived tabs.
    func didArchiveTabSet(in spaceID: UUID, tabIDs: [UUID], previousOrder: [UUID]) {
        pages.reconcile()
        pages.select()
        chrome.showNotice(
            .archivedTabs(count: tabIDs.count) { [browser, pages] in
                guard browser.selectedSpaceID == spaceID,
                    browser.restoreTabSet(
                        archivedTabIDs: tabIDs, addresses: [], openTabIDs: [], previousOrder: previousOrder, in: spaceID
                    )
                else {
                    return
                }
                pages.select()
            })
    }

    /// Whether the page the page commands act on shows a site, whose data
    /// the site commands clear.
    var commandPageShowsSite: Bool {
        commandPage?.live.displayURL?.host()?.isEmpty == false
    }

    /// Clears what the command page's site keeps in `category`, and says how
    /// it went.
    func clearCommandPageSiteData(_ category: BrowsingDataCategory) {
        guard let page = commandPage else { return }
        Task { [chrome] in await page.clearSiteData(category) { chrome.showNotice($0) } }
    }

    /// Copies `text` and says so.
    func copy(_ text: String) {
        if copyInline(text) { chrome.showNotice(.copied) }
    }

    /// Extracts structured data from the active webpage (or visible Split View
    /// panes for `.compareSplitPanes`) through the engine adapter, copies it
    /// to the pasteboard, and reports completion via `BrowserChromeState.showNotice`.
    func extractPage(format: PaletteExtractFormat, focus: String) -> Bool {
        let targets = extractionTargets(for: format)
        guard !targets.isEmpty else {
            chrome.showNotice(.failure(String(localized: "Open a webpage to extract")))
            return false
        }
        Task { @MainActor [chrome] in
            var inputs: [BrowserPageExtractionInput] = []
            for target in targets {
                guard let url = target.page.live.documentURL else { continue }
                let raw = try? await target.page.evaluateMainFrameScript(BrowserPageExtraction.readableMarkdownScript)
                if let captured = BrowserPageExtraction.decodeCapture(
                    raw, fallbackTitle: target.title, fallbackURL: url)
                {
                    inputs.append(captured)
                }
            }
            guard !inputs.isEmpty else {
                chrome.showNotice(.failure(String(localized: "Couldn’t read text from this page")))
                return
            }
            let output = await BrowserPageExtraction.extract(pages: inputs, format: format, focus: focus)
            guard !output.isEmpty, BrowserPageExtraction.copyToClipboard(output) else {
                chrome.showNotice(.failure(String(localized: "Couldn’t extract structured content")))
                return
            }
            chrome.showNotice(.extracted(format))
        }
        return true
    }

    private func extractionTargets(for format: PaletteExtractFormat) -> [(title: String, page: BrowserPage)] {
        if format == .compareSplitPanes, let space = browser.shownSpace,
            let groupID = browser.shownSplitGroupID(in: space)
        {
            return space.tabs.models
                .filter { $0.splitGroupID == groupID }
                .compactMap { tab in
                    guard let page = pages.residentPage(ofTab: tab.id), page.canCopyLinkToHighlight else { return nil }
                    return (tab.title, page)
                }
        }
        guard let page = commandPage, page.canCopyLinkToHighlight else { return [] }
        let title = browser.shownTab?.title ?? page.live.title ?? ""
        return [(title, page)]
    }

    private func copyInline(_ text: String) -> Bool {
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.setString(text, forType: .string)
    }

    /// Runs `command` when the window and its page allow it, putting an open
    /// palette away first unless the command opens or closes it itself.
    func perform(_ command: ShortcutCommand) {
        guard windowAllows(command), let action = BrowserMacCommand.of(command), action.isAvailable(self, command)
        else { return }
        if !action.managesPalette { chrome.dismissCommandPalette() }
        action.run(self, command)
    }

    /// Availability belongs to the same command used by menus and keys: the
    /// core says what the window's contents allow, and the command what the
    /// page and its engine can do. In particular, a disabled split shortcut
    /// must leave text selection alone.
    func canPerform(_ command: ShortcutCommand) -> Bool {
        windowAllows(command) && BrowserMacCommand.of(command)?.isAvailable(self, command) == true
    }

    /// Whether what the window shows allows `command`. The core judges a
    /// browser window's contents; a Quick Window shows only its page, so only
    /// the commands on the page run there.
    private func windowAllows(_ command: ShortcutCommand) -> Bool {
        if browser.workspaceModel?.kind.isPractice == true {
            return [.newTab, .previousSpace, .nextSpace].contains(command) && browser.allows(command)
        }
        guard quickWindowPage != nil else { return browser.allows(command) }
        return BrowserMacCommand.of(command)?.actsOnPage == true
    }

    /// Whether the palette lists `command` now: the core offers it, and a
    /// command that waits until it can run is able to.
    private func isListedInPalette(_ command: ShortcutCommand) -> Bool {
        guard command.isOffered(in: browser.core.state) else { return false }
        return BrowserMacCommand.of(command)?.waitsInPaletteUntilAvailable != true || canPerform(command)
    }

    /// What the menu bar calls `command` now, when that follows what the
    /// window shows, such as Reader's Show or Hide; nil for its own title.
    func menuTitle(of command: ShortcutCommand) -> LocalizedStringResource? {
        BrowserMacCommand.of(command)?.title(self)
    }

    /// Whether what `command` shows or hides is showing, for a command the
    /// menu bar checks; nil for any other.
    func isOn(_ command: ShortcutCommand) -> Bool? {
        BrowserMacCommand.of(command)?.isOn(self)
    }

    /// Shows the stop or Space a numbered selection leads to.
    func select(_ selection: NumberedSelection) {
        selection.select(on: self)
    }

    /// The page the page commands act on: a Quick Window's in front, or else
    /// the one the window's pool names, a Peek open over the active tab or
    /// the tab's own page.
    var commandPage: BrowserPage? {
        quickWindowPage ?? pages.commandPage
    }

    /// The page the window shows: a Quick Window's in front, or else the
    /// active tab's, even under a Peek. Reader, translation, the inspector,
    /// content blocking and engine moves act on it.
    var shownPage: BrowserPage? {
        quickWindowPage ?? pages.activePage
    }

    /// The Space of the page the window shows: a Quick Window's own, or else
    /// the one the browser window shows.
    var shownPageSpace: SpaceModel? {
        guard let page = quickWindowPage else { return browser.shownSpace }
        let assignment = BrowserSpaceRuntimeAssignment(spaceID: page.spaceID, profileID: page.profileID)
        return browser.spaceModel(matching: assignment)
    }

    /// Whether the page the page commands act on has a search to find again.
    var canFindAgain: Bool {
        commandPageSupports(.find) && commandPage?.canFindAgain == true
    }

    /// Whether the page the page commands act on has loaded a document.
    var hasCommandPage: Bool {
        commandPage?.live.documentURL != nil
    }

    var canZoom: Bool {
        commandPageSupports(.zoom) && commandPage?.developerViewport == nil
    }

    /// The same question as `supportsPageCapability` for the page the page
    /// commands act on.
    func commandPageSupports(_ capability: EngineCapability) -> Bool {
        hasCommandPage && commandPage?.pageEngine.registration.supports(capability) == true
    }

    /// Whether the page the window shows has loaded a document its engine can
    /// do `capability` for.
    func supportsPageCapability(_ capability: EngineCapability) -> Bool {
        shownPage?.live.documentURL != nil && shownPage?.pageEngine.registration.supports(capability) == true
    }

    /// The same question as `supportsPageCapability` for commands that are about
    /// the window rather than the document in it, so they stay available in the
    /// moment before a page exists, when the engine new pages open on answers.
    /// The shown page's own engine answers whenever there is one.
    func supportsEngineCapability(_ capability: EngineCapability) -> Bool {
        shownPage?.pageEngine.registration.supports(capability)
            ?? browser.core.state.defaultEngineSupports(capability)
    }

    /// Where each numbered selection command leads right now, per the core.
    var numberedSelections: [ShortcutCommand: NumberedSelection] {
        browser.core.numberedSelections(windowID: browser.windowID)
    }

    // MARK: - Windows

    func openNewTab() {
        chrome.openNewTab(isStartPageSelected: browser.shownTab?.surface == .startPage)
        prepareCommandPaletteEditor()
    }

    /// The next native text event may precede SwiftUI's idle render. Let
    /// the opening's field mount and take the keyboard before that event.
    private func prepareCommandPaletteEditor() {
        guard let targetWindowID, targetWindowID == browser.windowID, quickWindowPage == nil else { return }
        windows?.window(for: targetWindowID)?.contentView?.layoutSubtreeIfNeeded()
    }

    func openNewWindow() {
        windows?.open(.normal(sourceWindowID: targetWindowID), activation: .key)
    }

    func openBlankWindow() {
        guard !browser.isPrivateBrowsing, let space = browser.shownSpace, !spaceAccess.isLocked(space) else {
            return
        }
        windows?.open(
            .temporary(sourceWindowID: targetWindowID, assignment: BrowserSpaceRuntimeAssignment(space: space)),
            activation: .key)
    }

    func openPrivateWindow() {
        windows?.openPrivateWindow()
    }

    /// Opens a blank Quick Window in the Space this window shows, over the
    /// window, or with `wherePersonIs`, over the window the person is in in
    /// another app.
    func openQuickWindow(wherePersonIs: Bool = false) {
        guard let space = browser.shownSpace else { return }
        windows?.openQuickWindow(
            .empty(
                spaceAssignment: BrowserSpaceRuntimeAssignment(space: space), targetWindowID: targetWindowID,
                opensWherePersonIs: wherePersonIs))
    }

    func closeKeyWindow() {
        NSApp.keyWindow?.performClose(nil)
    }

    /// Closes the selected tab the way the core closes it, or the window when
    /// the core says only the window is left to close.
    func closeTabOrWindow() {
        // A Peek open over the tab closes first, as it is what shows.
        if pages.closePeek() { return }
        guard let selectedTab = browser.shownTab, let space = browser.shownSpace,
            !browser.closingLeavesOnlyTheWindow(selectedTab.id, in: space.id)
        else {
            closeKeyWindow()
            return
        }
        // A saved or pinned tab puts its page away, which the page host
        // follows once the core records it.
        if selectedTab.placement.isDurable {
            if BrowserDurableTabCloseAction(browser: browser, spaceAccess: spaceAccess).perform(
                BrowserTabRuntimeAssignment(
                    tabID: selectedTab.id, spaceID: space.id, profileID: space.profileID
                ))
            {
                pages.select()
            }
        } else if selectedTab.surface == .startPage {
            browser.closeTab(selectedTab.id)
            pages.reconcile()
            pages.select()
        } else {
            archiveSelectedTab()
        }
    }

    // MARK: - Conditions

    /// What the shown page offers for blocking on its site, where its Space blocks.
    var siteContentBlocking: SiteContentBlockingSwitch? {
        SiteContentBlockingSwitch(core: browser.core, spaceID: shownPageSpace?.id, url: shownPage?.live.documentURL)
    }

    var contentBlockingActionTitle: LocalizedStringResource {
        siteContentBlocking?.title ?? "Turn Off Blocking on This Site"
    }

    /// The engines the shown page can move to: every registered engine but
    /// its own, so the choice is there before any page opens on the others.
    var pageEngineMoves: [EngineKind] {
        shownPage?.corePage.otherEngines ?? []
    }

    // MARK: - Chrome

    func toggleSidebar() {
        if let toggle = chrome.sidebarToggle {
            toggle()
            return
        }
        if chrome.columnVisibility == .detailOnly {
            chrome.showSidebar()
        } else {
            chrome.hideSidebar()
        }
    }

    /// Edits the shown tab's address, or puts the editor away when it is
    /// already showing, as pressing its keys again does.
    func openLocation() {
        chrome.toggleLocation(browser.shownTab?.url ?? "")
        prepareCommandPaletteEditor()
    }

    // MARK: - Layout

    /// Where windows list their tabs, as Appearance settings keep it.
    var tabLayout: BrowserTabLayout {
        BrowserTabLayout.named(
            BrowserChromeAppearancePreference.defaults.string(forKey: BrowserChromeAppearancePreference.tabLayoutKey)
                ?? "")
    }

    /// Lists every window's tabs on top, or back in the sidebar.
    func toggleTabLayout() {
        guard browser.workspaceModel?.kind.isPractice != true else { return }
        BrowserChromeAppearancePreference.defaults.set(
            tabLayout.other.name, forKey: BrowserChromeAppearancePreference.tabLayoutKey)
    }

    /// Chooses a placement directly from any layout, without toggling through
    /// another placement or replacing the person's sidebar style and width.
    func placeTabs(layout: BrowserTabLayout, sidebarOnRight: Bool? = nil) {
        guard browser.workspaceModel?.kind.isPractice != true else { return }
        let defaults = BrowserChromeAppearancePreference.defaults
        if let sidebarOnRight, sidebarOnRight != self.sidebarOnRight {
            BrowserDeviceAppearanceStore.shared.sidebarOnRight = sidebarOnRight
        }
        if layout != tabLayout {
            defaults.set(layout.name, forKey: BrowserChromeAppearancePreference.tabLayoutKey)
        }
    }

    /// How the docked sidebar shows, as Appearance settings keep it.
    var sidebarStyle: BrowserSidebarStyle {
        BrowserSidebarStyle.named(
            BrowserChromeAppearancePreference.defaults.string(forKey: BrowserChromeAppearancePreference.sidebarStyleKey)
                ?? "")
    }

    /// Shows the sidebar as icons, or in full again, and brings a hidden
    /// sidebar back so the change shows.
    func toggleIconSidebar() {
        guard browser.workspaceModel?.kind.isPractice != true else { return }
        BrowserChromeAppearancePreference.defaults.set(
            sidebarStyle.other.name, forKey: BrowserChromeAppearancePreference.sidebarStyleKey)
        if chrome.columnVisibility == .detailOnly {
            chrome.isFloatingSidebarPresented = false
            chrome.showSidebar()
        }
    }

    private var sidebarOnRight: Bool {
        BrowserDeviceAppearanceStore.shared.sidebarOnRight
    }

    /// What the menu bar and the Command Bar call moving the sidebar to its
    /// other side.
    var sidebarSideSwitchTitle: LocalizedStringResource {
        sidebarOnRight ? "Move Sidebar to the Left" : "Move Sidebar to the Right"
    }

    /// Moves every window's sidebar to its other side, as Appearance settings
    /// do.
    func toggleSidebarSide() {
        guard browser.workspaceModel?.kind.isPractice != true else { return }
        BrowserDeviceAppearanceStore.shared.sidebarOnRight.toggle()
    }

    /// Opens local documents as ordinary tabs in the Space on screen.
    ///
    /// The archive entry follows the active page's engine, not the platform: a
    /// panel offering a `.webarchive` to Chromium would be offering a document
    /// the engine cannot read.
    func openFile() {
        guard let space = browser.shownSpace else { return }
        let assignment = BrowserSpaceRuntimeAssignment(space: space)
        let format = pages.activePage?.pageEngine.registration.archiveFormat ?? .registered
        let actions = self
        Task { @MainActor in
            let panel = NSOpenPanel()
            panel.allowedContentTypes = format.openableContentTypes
            panel.allowsMultipleSelection = true
            panel.canChooseDirectories = false
            panel.canChooseFiles = true
            panel.title = String(localized: "Open File")
            panel.prompt = String(localized: "Open")
            let response: NSApplication.ModalResponse
            if let window = NSApp.keyWindow {
                response = await panel.beginSheetModal(for: window)
            } else {
                response = panel.runModal()
            }
            guard response == .OK else { return }
            actions.openLocalDocuments(panel.urls, in: assignment)
        }
    }

    func openLocalDocuments(
        _ urls: [URL],
        in assignment: BrowserSpaceRuntimeAssignment
    ) {
        var selected: URL?
        for url in urls where ExternalLocalDocument.accepts(url) {
            guard browser.openNewTab(url: url, matching: assignment) != nil else { continue }
            selected = url
        }
        guard let selected else { return }
        pages.select()
        pages.load(selected)
        chrome.dismissCommandPalette()
    }

    // MARK: - Page

    /// Moves the shown page to `engine`, which loads what it showed there.
    func movePage(to engine: EngineKind) {
        shownPage?.corePage.move(to: engine)
    }

    /// Translates the whole shown page, which its translation toolbar then
    /// follows.
    func translatePage() {
        shownPage?.translation.present()
    }

    func copyPageLink() {
        guard let outcome = commandPage?.copyPageLinkWithOutcome() else { return }
        chrome.showNotice(.linkCopied(removedTrackers: outcome.removedParameterCount))
    }

    func copyPageLinkAsMarkdown() {
        guard let outcome = commandPage?.copyPageLinkAsMarkdownWithOutcome() else { return }
        chrome.showNotice(.markdownLinkCopied(removedTrackers: outcome.removedParameterCount))
    }

    func copyLinkToHighlight() {
        guard let page = commandPage else { return }
        Task { _ = await page.copyLinkToHighlight() }
    }

    /// Turns blocking off, or on again, for the site of the page the window
    /// shows, in its Space, and reloads the page so the change shows.
    func toggleContentBlocking() {
        guard let toggle = siteContentBlocking, (try? browser.core.send(toggle.intent)) != nil else { return }
        Task {
            await pages.reconcileContentBlocking()
            pages.reload(.standard)
        }
    }

    /// Starts the element picker in the page the window shows.
    func blockElement() {
        guard let page = commandPage else { return }
        Task { await page.pickElementToBlock() }
    }

    /// What the person blocked on the site of the page the window shows.
    var commandPageBlockedElements: BrowserBlockedElements {
        BrowserBlockedElements(core: browser.core, pageURL: commandPage?.live.displayURL)
    }

    /// Shows again what the person blocked on the site of the page the window
    /// shows, reloading the page once the rules without it are in force.
    func showBlockedElements() {
        let elements = commandPageBlockedElements
        Task {
            await elements.show(refresh: { await pages.reloadContentBlocking() }, reload: { pages.reload(.standard) })
        }
    }

    func zoomIn() {
        guard let page = commandPage, page.zoomIn() else { return }
        chrome.showPageZoomFeedback(page.pageZoom.pageZoomPercentage)
    }

    func zoomOut() {
        guard let page = commandPage, page.zoomOut() else { return }
        chrome.showPageZoomFeedback(page.pageZoom.pageZoomPercentage)
    }

    func resetZoom() {
        guard let page = commandPage, page.resetZoom() else { return }
        chrome.showPageZoomFeedback(page.pageZoom.pageZoomPercentage)
    }

    /// Reloads a Quick Window's page in front or a Peek open over the active
    /// tab, or else the tab, which the pool brings back when its page went.
    func reload(_ mode: BrowserPageReloadMode) {
        if let page = quickWindowPage ?? pages.peekPage {
            page.performReload(mode)
        } else {
            pages.reload(mode)
        }
    }

    // MARK: - Tabs

    /// Pins or unpins the tab this window shows, and tells the person why
    /// the core refused it, such as a full pinned section.
    func toggleSelectedTabPinned() {
        guard let tab = browser.shownTab else { return }
        do throws(Rejection) {
            guard try browser.togglePin(tab.id) else { return }
        } catch {
            BrowserNoticeCenter.shared.post(.failure(error.explanation))
            return
        }
        pages.select()
    }

    /// Moves the tab this window shows into Saved Tabs, or a saved one back
    /// to Current Tabs, as the sidebar's Save and Move to Current Tabs do.
    func toggleSelectedTabSaved() {
        guard let tab = browser.shownTab, !tab.isStartPage else { return }
        guard browser.moveTab(tab.id, to: tab.placement == .saved ? .current : .saved) else { return }
        pages.select()
    }

    func duplicateSelectedTab() {
        guard browser.duplicateSelectedTab() != nil else { return }
        pages.reconcile()
        pages.select()
    }

    func reopenClosedTab() {
        guard browser.reopenClosedTab() else { return }
        pages.select()
    }

    /// Archives every open tab of the Space on screen at once, leaving its
    /// pinned and saved tabs, as Arc's Command-Shift-K did and the divider's
    /// Clear does. Reopen Closed Tab brings them all back from the archive.
    func clearUnpinnedTabs() {
        guard let shown = browser.shownSpace,
            let space = browser.selectedUnlockedSpace(
                matching: BrowserSpaceRuntimeAssignment(space: shown), accessController: spaceAccess),
            browser.clearCurrentTabs(matching: BrowserSpaceRuntimeAssignment(space: space))
        else { return }
        pages.reconcile()
        pages.select()
    }

    /// Whether the Space on screen has open tabs to clear.
    var canClearUnpinnedTabs: Bool {
        browser.shownSpace?.tabs.models.contains { $0.placement == .current && !$0.isStartPage } == true
    }

    func archiveSelectedTab() {
        guard browser.archiveSelectedTab() != nil else { return }
        pages.reconcile()
        pages.select()
    }

    func selectPreviousTab() {
        selectAdjacentTab(.previous)
    }

    func selectNextTab() {
        selectAdjacentTab(.next)
    }

    func selectMostRecentTab() {
        guard browser.showMostRecentTab() else { return }
        pages.select()
    }

    func selectLeastRecentTab() {
        guard browser.showLeastRecentTab() else { return }
        pages.select()
    }

    /// Shows the tab or split a held Most Recent Tab shortcut chose.
    func selectRecentTab(_ item: RecentTabItem) {
        guard browser.showRecentTab(item) else { return }
        pages.select()
    }

    func selectAdjacentTab(_ direction: AdjacentDirection) {
        guard browser.selectAdjacentTab(direction) != nil else { return }
        pages.select()
    }

    /// Shows the tab a numbered command leads to, in the Space this window shows.
    func selectTab(_ tabID: UUID?, in spaceID: UUID) {
        guard let tabID, spaceID == browser.selectedSpaceID else { return }
        browser.selectTab(tabID)
        pages.select()
    }

    // MARK: - Split View

    /// The cards the content area is presenting right now, focused member
    /// included. One element means the selection is an ordinary tab.
    var presentedSplitMembers: [TabStateModel] {
        browser.shownCards
    }

    /// Adds the next eligible tab in the selected tab's own section to its
    /// split, creating the group when there is none yet.
    func splitWithNextTab() {
        guard let space = browser.shownSpace,
            let selectedTabID = browser.selectedTabID(in: space.id),
            let candidate = browser.nextSplitJoinCandidate,
            browser.addTabToSplit(
                BrowserTabDragItem(tabID: candidate, spaceID: space.id, profileID: space.profileID),
                joining: selectedTabID,
                at: nil
            )
        else { return }
        pages.select()
    }

    /// Moves focus one card along the presented run and wraps at both ends.
    ///
    /// Focus is selection, so this is `selectTab` and nothing else: the URL
    /// bar, find bar, and every page command follow the selection pipeline they
    /// already followed before splits existed.
    func focusAdjacentSplitCard(offset: Int) {
        let members = presentedSplitMembers
        guard members.count > 1,
            let selectedTabID = browser.shownTab?.id,
            let index = members.firstIndex(where: { $0.id == selectedTabID })
        else { return }
        let count = members.count
        let wrappedIndex = (index + offset % count + count) % count
        browser.selectTab(members[wrappedIndex].id)
        pages.select()
    }

    /// The on-screen direction resolved against this shell's layout, so a menu
    /// item and the palette ask the same question the same way.
    func canMoveFocusedSplitCard(
        _ direction: BrowserSplitCardMoveDirection
    ) -> Bool {
        canMoveFocusedSplitCard(
            offset: direction.memberOffset(layoutDirection: layoutDirection)
        )
    }

    func moveFocusedSplitCard(_ direction: BrowserSplitCardMoveDirection) {
        moveFocusedSplitCard(
            offset: direction.memberOffset(layoutDirection: layoutDirection)
        )
    }

    /// Whether the focused card has anywhere to go `offset` slots along.
    func canMoveFocusedSplitCard(offset: Int) -> Bool {
        guard let space = browser.shownSpace,
            let selectedTabID = browser.selectedTabID(in: space.id)
        else { return false }
        return browser.canMoveSplitMember(
            selectedTabID,
            by: offset,
            matching: BrowserSpaceRuntimeAssignment(space: space)
        )
    }

    /// Slides the focused card along its split run.
    ///
    /// No `pages.select(session:)` afterwards, unlike every other split command
    /// here: the selection is the same tab and the same set of cards is on
    /// screen, so there is nothing for the pool to reconcile. The column row
    /// reads member order straight from the session and re-lays itself out.
    func moveFocusedSplitCard(offset: Int) {
        guard let space = browser.shownSpace,
            let selectedTabID = browser.selectedTabID(in: space.id)
        else { return }
        browser.moveSplitMember(
            selectedTabID,
            by: offset,
            matching: BrowserSpaceRuntimeAssignment(space: space)
        )
    }

    /// Drops the focused card out of its split and leaves it an ordinary tab.
    func removeSelectedTabFromSplit() {
        guard let space = browser.shownSpace,
            let selectedTabID = browser.selectedTabID(in: space.id),
            browser.removeTabFromSplit(
                selectedTabID,
                matching: BrowserSpaceRuntimeAssignment(space: space)
            )
        else { return }
        pages.select()
    }

    /// "Separate All Tabs": every card in the presented split becomes a tab.
    func separateSplitTabs() {
        guard let space = browser.shownSpace,
            let selectedTabID = browser.selectedTabID(in: space.id),
            browser.dissolveSplit(
                containing: selectedTabID,
                matching: BrowserSpaceRuntimeAssignment(space: space)
            )
        else { return }
        pages.select()
    }

    func arrangeSplit(_ arrangement: SplitArrangement, targetCount: Int? = nil) {
        do throws(Rejection) {
            guard try browser.arrangeShownSplit(arrangement, targetCount: targetCount) else { return }
        } catch {
            BrowserNoticeCenter.shared.post(.failure(error.explanation))
            return
        }
        pages.select()
    }

    func cycleSplitArrangement() {
        guard let space = browser.shownSpace,
            let groupID = browser.shownSplitGroupID(in: space)
        else { return }
        let memberCount = presentedSplitMembers.count
        let next: SplitArrangement =
            switch browser.shownSplitArrangement {
            case .columns: .rows
            case .rows: memberCount >= 3 ? .grid : .columns
            case .grid: .columns
            }
        browser.setSplitArrangement(
            next,
            groupID: groupID,
            matching: BrowserSpaceRuntimeAssignment(space: space)
        )
    }

    // MARK: - Spaces

    func selectPreviousSpace() {
        selectAdjacentSpace(.previous)
    }

    func selectNextSpace() {
        selectAdjacentSpace(.next)
    }

    func selectAdjacentSpace(_ direction: BrowserSpaceSwipeDirection) {
        guard browser.selectAdjacentSpace(direction) != nil else { return }
        pages.selectSpace(in: browser)
    }

    func selectSpace(_ spaceID: UUID) {
        browser.selectSpace(spaceID)
        pages.selectSpace(in: browser)
    }
}
