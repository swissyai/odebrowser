import AppKit
import Observation

/// One window's welcome walkthrough. The person does each step in this live
/// window; the controller hears only outcomes (the Command Bar opening, a row
/// chosen, a tab saved, a site entered) and the keys the step draws, never
/// what is typed. Only how it ended is kept.
@Observable
@MainActor
final class BrowserWalkthrough {
    // MARK: - Types

    enum Disposition: String {
        case finished, skipped
    }

    /// How step 1's surface hands over to the live window after the chord.
    enum Handover: Equatable {
        /// The surface is up and waiting for the chord.
        case waiting
        /// The chord landed: the words fade, the keys sink flush, the figures
        /// react once, and the surface melts away from the window.
        case answering(since: Date)
    }

    // MARK: - Static Variables

    static let defaultsKey = "Walkthrough.Disposition"
    /// From the chord to the surface being gone, after which step 2 shows.
    static let handoverDuration: TimeInterval = 1.15

    // MARK: - Variables

    private(set) var state = BrowserWalkthroughState()
    private(set) var handover = Handover.waiting
    private(set) var disposition: Disposition?
    /// When the shown step's words appeared, for the 200 ms fade.
    private(set) var stepShownAt = Date.distantPast
    let mirror = BrowserWalkthroughKeyMirror()
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private weak var browser: BrowserStore?
    @ObservationIgnored private weak var chrome: BrowserChromeState?
    @ObservationIgnored private weak var hostWindow: NSWindow?
    @ObservationIgnored private var guide: BrowserTabRuntimeAssignment?
    @ObservationIgnored private var keyMonitor: Any?
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    @ObservationIgnored private var hintTask: Task<Void, Never>?
    @ObservationIgnored private var handoverTask: Task<Void, Never>?
    @ObservationIgnored private var savedTabs: Set<UUID> = []

    var isRunning: Bool { state.isRunning }
    var step: BrowserWalkthroughStep? { state.step }
    /// Whether step 1's full surface is on the window.
    var showsSurface: Bool { state.step == .pressCommandT || isAnswering }
    var isAnswering: Bool {
        if case .answering = handover { return true }
        return false
    }

    // MARK: - Initializers

    init(defaults: UserDefaults?, browser: BrowserStore, chrome: BrowserChromeState) {
        self.defaults = defaults
        self.browser = browser
        self.chrome = chrome
        disposition = defaults?.string(forKey: Self.defaultsKey).flatMap(Disposition.init(rawValue:))
    }

    isolated deinit {
        stopObserving()
        hintTask?.cancel()
        handoverTask?.cancel()
    }

    // MARK: - Actions - Lifecycle

    func attach(to window: NSWindow) {
        hostWindow = window
        if isRunning { startObserving() }
    }

    /// Starts the first run's walkthrough over the guide setup opened, once.
    func start(after guide: BrowserTabRuntimeAssignment?, automatically: Bool) {
        guard let browser, !browser.isPrivateBrowsing, !browser.isTemporaryWorkspace,
            !automatically || disposition == nil
        else { return }
        self.guide = guide
        begin()
    }

    /// Starts again from step 1, as typing "getting started" in the Command Bar does.
    func restart() {
        guard let browser, !browser.isPrivateBrowsing, !browser.isTemporaryWorkspace else { return }
        begin()
    }

    private func begin() {
        state.start()
        handover = .waiting
        handoverTask?.cancel()
        mirror.releaseAll()
        enterStep()
        startObserving()
    }

    /// Ends at once with every choice left as it was.
    func skip() {
        guard isRunning else { return }
        state.skip()
        end(.skipped)
    }

    private func end(_ disposition: Disposition) {
        self.disposition = disposition
        defaults?.set(disposition.rawValue, forKey: Self.defaultsKey)
        hintTask?.cancel()
        handoverTask?.cancel()
        handover = .waiting
        mirror.releaseAll()
        stopObserving()
        keepGuideSaved()
        guide = nil
        // Steps 5 to 10 come later; until they do, a finished walkthrough
        // opens Getting Started, as the first run always has.
        if disposition == .finished {
            chrome?.dismissCommandPalette()
            browser?.openGettingStarted()
        }
    }

    /// Setup opens the guide among the open tabs; however the walkthrough
    /// ends, the guide stays among the saved tabs, where it has always been kept.
    private func keepGuideSaved() {
        guard let guide, let browser, !browser.isPrivateBrowsing,
            let space = browser.spaceModel(guide.spaceID), space.profileID == guide.profileID,
            space.tabs.model(guide.tabID)?.placement == .current
        else { return }
        _ = browser.moveSessionTab(guide.tabID, in: guide.spaceID, to: .saved)
    }

    // MARK: - Actions - Real outcomes

    /// The Command Bar opened. Step 1 counts it only when the person's own
    /// Command and T are down: a click, a menu or a hint never complete it.
    func commandBarOpened() {
        guard state.step == .pressCommandT, mirror.held.contains(.command),
            mirror.held.contains(.character("t"))
        else { return }
        receive(.commandBarOpenedByChord)
    }

    /// A Command Bar row took the person somewhere.
    func wentSomewhereFromCommandBar() {
        receive(.wentSomewhereFromCommandBar)
    }

    /// The session changed; a tab newly among the saved tabs finishes step 3.
    func sessionChanged() {
        guard state.step == .saveTab else { return }
        let now = currentSavedTabs()
        if !now.subtracting(savedTabs).isEmpty { receive(.tabSaved) }
        savedTabs = now
    }

    /// An everyday move was made somewhere in Ode; only one made in this
    /// window counts: a site search is entered in this window's open Command
    /// Bar, or in the key window when that is this one.
    func moveMade(_ move: BrowserGettingStartedMove) {
        guard move == .siteSearch,
            hostWindow == nil || chrome?.isCommandPalettePresented == true || NSApp.keyWindow === hostWindow
        else { return }
        receive(.siteSearchEntered)
    }

    private func receive(_ event: BrowserWalkthroughEvent) {
        let from = state.step
        guard state.receive(event) else { return }
        hintTask?.cancel()
        mirror.cancelHint()
        if from == .pressCommandT {
            answerChord()
        } else {
            enterStep()
        }
        if state.ending == .finished { end(.finished) }
    }

    /// The chord landed: step 1's surface answers, then gives the window back.
    private func answerChord() {
        handover = .answering(since: Date())
        handoverTask?.cancel()
        handoverTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(Int(Self.handoverDuration * 1000)))
            guard !Task.isCancelled, let self else { return }
            self.handover = .waiting
            self.enterStep()
        }
    }

    private func enterStep() {
        stepShownAt = Date()
        if state.step == .saveTab { savedTabs = currentSavedTabs() }
        armHint()
    }

    private func currentSavedTabs() -> Set<UUID> {
        Set(
            browser?.spaceModels.flatMap { space in space.tabs.models.filter { $0.placement == .saved }.map(\.id) }
                ?? [])
    }

    // MARK: - Actions - Hint

    /// After ten seconds without the step's action, its keys play it once by
    /// themselves. The hint changes only what the keys draw.
    private func armHint() {
        hintTask?.cancel()
        guard let step = state.step, !step.keys.isEmpty else { return }
        hintTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(BrowserWalkthroughKeyMirror.hintDelay))
            guard !Task.isCancelled, let self, self.state.step == step, !self.isAnswering else { return }
            self.mirror.playHint(step.keys)
        }
    }

    // MARK: - Actions - Keys

    /// The keys `command` is bound to now, as Getting Started draws them.
    func shortcut(for command: ShortcutCommand) -> BrowserShortcut? {
        browser?.core.state.shortcuts[command]?.keys.flatMap(BrowserShortcut.init(boundKeys:))
    }

    /// The shell calls this before routing a key down. It never consumes it.
    func observeKeyDown(_ event: NSEvent) {
        guard isRunning, accepts(event) else { return }
        update(with: event)
    }

    private func accepts(_ event: NSEvent) -> Bool {
        guard let hostWindow else { return false }
        if let window = event.window { return window === hostWindow }
        return hostWindow.isKeyWindow
    }

    private func update(with event: NSEvent) {
        let flags = event.modifierFlags
        switch event.type {
        case .flagsChanged:
            mirror.modifiersChanged(command: flags.contains(.command), option: flags.contains(.option))
        case .keyDown:
            mirror.modifiersChanged(command: flags.contains(.command), option: flags.contains(.option))
            if let key = Self.key(for: event), !event.isARepeat { mirror.keyDown(key) }
        case .keyUp:
            if let key = Self.key(for: event) { mirror.keyUp(key) }
        default:
            break
        }
    }

    /// The walkthrough's name for the key `event` is about, when it draws one.
    static func key(for event: NSEvent) -> BrowserWalkthroughKey? {
        switch event.keyCode {
        case 36, 76: return .enter
        case 48: return .tab
        case 124: return .rightArrow
        default:
            guard let text = event.charactersIgnoringModifiers?.lowercased(), text.count == 1,
                let scalar = text.unicodeScalars.first, CharacterSet.alphanumerics.contains(scalar)
            else { return nil }
            return .character(text)
        }
    }

    // MARK: - Actions - Observation lifetime

    private func startObserving() {
        guard hostWindow != nil, keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyUp, .flagsChanged]) { [weak self] event in
            guard let self, self.isRunning, self.accepts(event) else { return event }
            self.update(with: event)
            return event
        }
        let center = NotificationCenter.default
        for name in [NSWindow.didResignKeyNotification, NSApplication.didResignActiveNotification] {
            observers.append(
                center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.mirror.releaseAll() }
                })
        }
        observers.append(
            center.addObserver(forName: BrowserGettingStartedMoves.moveMade, object: nil, queue: .main) {
                [weak self] note in
                let move = (note.userInfo?["move"] as? String).flatMap(BrowserGettingStartedMove.init(rawValue:))
                MainActor.assumeIsolated { if let move { self?.moveMade(move) } }
            })
        if let hostWindow {
            observers.append(
                center.addObserver(forName: NSWindow.willCloseNotification, object: hostWindow, queue: .main) {
                    [weak self] _ in MainActor.assumeIsolated { self?.skip() }
                })
        }
    }

    private func stopObserving() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
    }
}
