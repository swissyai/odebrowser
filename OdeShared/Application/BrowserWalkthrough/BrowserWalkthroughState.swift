import Foundation

/// The welcome walkthrough's steps, in order. The person does each one in
/// their real window; a step ends only on its real action or on Skip.
enum BrowserWalkthroughStep: Int, CaseIterable, Sendable {
    case pressCommandT = 1
    case goSomewhere
    case saveTab
    case searchSite

    /// How many steps the walkthrough counts in its progress marks, including
    /// the ones still to come after the steps built so far.
    static let markCount = 10

    var heading: String {
        switch self {
        case .pressCommandT: String(localized: "Press ⌘T")
        case .goSomewhere: String(localized: "Type where you want to go. Press Enter.")
        case .saveTab: String(localized: "Save this tab")
        case .searchSite: String(localized: "Search a site")
        }
    }

    var line: String? {
        switch self {
        case .pressCommandT: String(localized: "Everything in Ode starts here.")
        case .goSomewhere: nil
        case .saveTab: String(localized: "Drag it above the line. Saved tabs stay put.")
        case .searchSite: String(localized: "Type the site, then press Tab.")
        }
    }

    /// The keys the step shows, in the order they are pressed.
    var keys: [BrowserWalkthroughKey] {
        switch self {
        case .pressCommandT: [.command, .character("t")]
        case .goSomewhere: [.enter]
        case .saveTab: []
        case .searchSite: [.tab]
        }
    }

    /// The real outcome that completes the step.
    var completion: BrowserWalkthroughEvent {
        switch self {
        case .pressCommandT: .commandBarOpenedByChord
        case .goSomewhere: .wentSomewhereFromCommandBar
        case .saveTab: .tabSaved
        case .searchSite: .siteSearchEntered
        }
    }
}

/// What the person did in the window, as the walkthrough hears of it.
enum BrowserWalkthroughEvent: Equatable, Sendable {
    case commandBarOpenedByChord
    case wentSomewhereFromCommandBar
    case tabSaved
    case siteSearchEntered
}

/// A key the walkthrough draws, mirrored from the real keyboard.
enum BrowserWalkthroughKey: Hashable, Sendable {
    case command
    case option
    case enter
    case tab
    case rightArrow
    /// A letter or digit key, by its unmodified character in lower case.
    case character(String)

    var legend: String {
        switch self {
        case .command: "⌘"
        case .option: "⌥"
        case .enter: String(localized: "enter")
        case .tab: String(localized: "tab")
        case .rightArrow: "→"
        case .character(let text): text.uppercased()
        }
    }

    /// What VoiceOver reads for the key.
    var name: String {
        switch self {
        case .command: String(localized: "Command")
        case .option: String(localized: "Option")
        case .enter: String(localized: "Enter")
        case .tab: String(localized: "Tab")
        case .rightArrow: String(localized: "Right Arrow")
        case .character(let text): text.uppercased()
        }
    }

    /// Command and Option take the modifier tint when pressed; every other key the key tint.
    var isModifier: Bool { self == .command || self == .option }
}

/// Where the walkthrough is: the step on screen and how many are done. Pure
/// state, so the order, Skip and the restart are tested without a window.
struct BrowserWalkthroughState: Equatable, Sendable {
    // MARK: - Types

    enum Ending: Equatable, Sendable {
        /// Every built step was done.
        case finished
        /// Skip ended it, with every choice left as it was.
        case skipped
    }

    // MARK: - Variables

    private(set) var step: BrowserWalkthroughStep?
    private(set) var done = 0
    private(set) var ending: Ending?
    /// Steps that could not apply in this window and were passed over.
    private(set) var passedOver: [BrowserWalkthroughStep] = []

    var isRunning: Bool { step != nil }

    /// What VoiceOver reads for the progress marks.
    var progressDescription: String {
        String(localized: "\(done) of \(BrowserWalkthroughStep.markCount) done")
    }

    // MARK: - Actions

    /// Starts from step 1, as the first run and "getting started" both do.
    mutating func start() {
        step = .pressCommandT
        done = 0
        ending = nil
        passedOver = []
    }

    /// Hears a real outcome; only the current step's own one moves it on.
    /// Answers whether it did.
    @discardableResult
    mutating func receive(_ event: BrowserWalkthroughEvent, applies: (BrowserWalkthroughStep) -> Bool = { _ in true })
        -> Bool
    {
        guard let step, step.completion == event else { return false }
        done += 1
        advance(after: step, applies: applies)
        return true
    }

    /// Ends the walkthrough at once with defaults.
    mutating func skip() {
        guard isRunning else { return }
        step = nil
        ending = .skipped
    }

    private mutating func advance(after step: BrowserWalkthroughStep, applies: (BrowserWalkthroughStep) -> Bool) {
        var next = BrowserWalkthroughStep(rawValue: step.rawValue + 1)
        // A step that cannot apply is passed over without comment and stays
        // on the Getting Started list.
        while let candidate = next, !applies(candidate) {
            passedOver.append(candidate)
            next = BrowserWalkthroughStep(rawValue: candidate.rawValue + 1)
        }
        self.step = next
        if next == nil { ending = .finished }
    }
}
