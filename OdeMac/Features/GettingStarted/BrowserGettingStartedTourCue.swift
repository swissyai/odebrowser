import SwiftUI

/// One instruction, why it matters, and the keys that do it, shared by the
/// guide and the real palette.
struct BrowserGettingStartedTourCue: View {
    // MARK: - Types

    /// How much room the cue takes: the guide's page, a short page or the
    /// Command Bar, and a short Command Bar.
    enum Size {
        case large, medium, small

        var headlineSize: CGFloat { self == .large ? 32 : self == .medium ? 24 : 18 }
        var textSize: CGFloat { self == .large ? 15 : self == .medium ? 14 : 12 }
        var reasonSpacing: CGFloat { self == .large ? OdeSpacing.small : OdeSpacing.extraSmall }
        var actionSpacing: CGFloat {
            self == .large ? OdeSpacing.extraLarge : self == .medium ? OdeSpacing.medium : OdeSpacing.small
        }
        /// The height the keys take, which the row keeps while it is empty.
        var keysHeight: CGFloat { self == .large ? 76 : self == .medium ? 52 : 24 }
        /// The height a completed step's chip takes.
        static let completedHeight: CGFloat = 24
    }

    // MARK: - Variables

    let tour: BrowserGettingStartedTour
    let runCommand: (ShortcutCommand) -> Bool
    var size = Size.large
    /// Keeps the rows for the keys and for a completed step at their full
    /// height while they are empty, so what sits below stays put from step
    /// to step.
    var reservesRows = false
    /// Ends with the step count and Skip tour, as the Command Bar shows them.
    var showsProgress = false
    @State private var couldNotRun = false

    private var opensCommandBar: Bool {
        tour.step == .commandBar || tour.step == .answer && !tour.isCommandBarPresented
    }

    private var cue: LocalizedStringKey {
        if couldNotRun { return "Try that again." }
        if opensCommandBar { return "Open the Command Bar" }
        if tour.step == .answer {
            if tour.answerIsReady { return "Copy this answer" }
            return tour.answerIsAvailable ? "Choose an answer" : "Type 1 cup in tbsp"
        }
        if tour.step == .save { return "Save this tab" }
        return "You're at home"
    }

    private var reason: LocalizedStringKey {
        if opensCommandBar { return "Find an open tab, search the web or run a command. It all starts here." }
        if tour.step == .answer { return "Ode works it out here. No page to open." }
        if tour.step == .save {
            guard let lifetime = tour.openTabLifetime, let interval = Self.interval(lifetime) else {
                return "Saved tabs stay put."
            }
            return "Saved tabs stay put. Open tabs you leave alone for \(interval) move to Archive."
        }
        return "No account. No AI unless you turn it on. Your tabs export any time."
    }

    private var shownShortcut: BrowserShortcut? { tour.heldShortcut ?? tour.expectedShortcut }

    // MARK: - Actions - Presentation

    var body: some View {
        VStack(spacing: 0) {
            Text(cue)
                .font(OdeTypography.display(size.headlineSize))
                .accessibilityAddTraits(.isHeader)
            Text(reason)
                .font(OdeTypography.sans(size.textSize))
                .foregroundStyle(OdeBrandTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, size.reasonSpacing)
            if showsProgress, size == .small {
                // A short Command Bar keeps its answer in view: the keys sit
                // between the count and Skip tour.
                HStack(spacing: OdeSpacing.medium) {
                    count
                    Spacer(minLength: 0)
                    action
                    completed
                    Spacer(minLength: 0)
                    BrowserGettingStartedTourSkip(tour: tour)
                }
                .padding(.top, size.actionSpacing)
            } else {
                row(reserving: size.keysHeight, alignment: .top) { action }
                    .padding(.top, size.actionSpacing)
                row(reserving: Size.completedHeight, alignment: .center) { completed }
                    .padding(.top, OdeSpacing.medium)
                if showsProgress {
                    HStack(spacing: OdeSpacing.medium) {
                        count
                        Spacer(minLength: 0)
                        BrowserGettingStartedTourSkip(tour: tour)
                    }
                    .padding(.top, size.actionSpacing)
                }
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .onChange(of: tour.step) { couldNotRun = false }
        .onChange(of: tour.answerIsReady) { couldNotRun = false }
    }

    /// A row that keeps `height` while it is empty, when the cue reserves its rows.
    private func row<Content: View>(
        reserving height: CGFloat, alignment: Alignment, @ViewBuilder content: () -> Content
    ) -> some View {
        ZStack(alignment: alignment) {
            if reservesRows {
                Color.clear.frame(height: height)
            }
            content()
        }
    }

    /// The keys the step asks for, Save where saving has no keys yet, or,
    /// once the tour is done, where the guide stays.
    @ViewBuilder private var action: some View {
        if tour.step == .finished {
            Text("This guide stays under Saved. Type get started in the Command Bar to open it again.")
                .font(OdeTypography.sans(size.textSize))
                .foregroundStyle(OdeBrandTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        } else if let shownShortcut {
            if shownShortcut == tour.expectedShortcut {
                Button {
                    perform()
                } label: {
                    keys(shownShortcut)
                }
                .buttonStyle(OdeChromeButtonStyle(controlSize: nil, cornerRadius: OdeRadius.control))
                .accessibilityLabel(Text(cue))
            } else {
                keys(shownShortcut)
            }
        } else if tour.step == .save {
            Button("Save", systemImage: "bookmark", action: perform)
                .buttonStyle(.odePrimary)
                .accessibilityIdentifier("getting-started-tour-save")
        } else if opensCommandBar {
            Button(action: perform) {
                Label("Try it", systemImage: "play")
            }
            .buttonStyle(.odeSecondary)
            .accessibilityLabel(Text(cue))
        }
    }

    @ViewBuilder private var completed: some View {
        if let completed = tour.completedShortcut, tour.heldShortcut == nil {
            HStack(spacing: OdeSpacing.small) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(OdeBrandTheme.accent)
                BrowserGettingStartedTourKeycaps(
                    keys: completed.keycapLabels, confirmed: true, compact: true,
                    spokenDescription: completed.spokenDescription)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Completed: \(completed.spokenDescription)"))
        }
    }

    @ViewBuilder private var count: some View {
        if let position = tour.step.position {
            BrowserGettingStartedTourCount(position: position)
        }
    }

    private func keys(_ shortcut: BrowserShortcut) -> some View {
        BrowserGettingStartedTourKeycaps(
            keys: shortcut.keycapLabels, confirmed: false,
            pressedKeys: tour.pressedKeys(for: shortcut), compact: size == .small, small: size == .medium,
            spokenDescription: shortcut.spokenDescription)
    }

    private func perform() {
        if tour.step == .answer, tour.isCommandBarPresented {
            couldNotRun = !tour.copyAnswer()
        } else {
            couldNotRun = !runCommand(tour.step == .save ? .toggleSelectedTabSaved : .newTab)
        }
    }

    // MARK: - Actions - Formatting

    /// How long an open tab may go unused, in the units Settings names it:
    /// hours up to a day, days beyond, as "12 hours" or "7 days".
    private static func interval(_ lifetime: TimeInterval) -> String? {
        let day: TimeInterval = 86_400
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        formatter.maximumUnitCount = 1
        formatter.allowedUnits = lifetime > day && lifetime.truncatingRemainder(dividingBy: day) == 0 ? .day : .hour
        return formatter.string(from: lifetime)
    }
}

/// Where the tour stands, as "2 of 3".
struct BrowserGettingStartedTourCount: View {
    let position: Int

    var body: some View {
        Text("\(position) of \(BrowserGettingStartedTour.Step.count)")
            .font(OdeTypography.sans(13).monospacedDigit())
            .foregroundStyle(OdeBrandTheme.textSecondary)
    }
}

/// Leaves the tour for the browser; the guide stays in the sidebar.
struct BrowserGettingStartedTourSkip: View {
    let tour: BrowserGettingStartedTour

    var body: some View {
        Button("Skip tour") { tour.finishBrowsing(completed: false) }
            .buttonStyle(.odeSecondary)
            .accessibilityIdentifier("getting-started-tour-skip")
    }
}
