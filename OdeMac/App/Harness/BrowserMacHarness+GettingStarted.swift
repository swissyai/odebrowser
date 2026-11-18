#if DEBUG || ODE_REVIEW_BUILD

    import AppKit

    /// The harness's Getting Started commands: open the guide at one of the
    /// everyday moves, mark moves done as making them would, and finish the
    /// tour's answer step without the pasteboard.
    extension BrowserMacHarness {
        // MARK: - Actions - Getting Started

        /// Opens Getting Started on the everyday move `move`, as Help >
        /// Getting Started with Ode does, and marks the moves `done` names.
        func showGettingStartedMove(_ arguments: [String: Any]) throws -> [String: Any] {
            guard let moves = shell.application?.gettingStartedMoves else {
                throw Failure(description: "The browser is not running")
            }
            if arguments["reset"] as? Bool == true { moves.reset() }
            for name in arguments["done"] as? [String] ?? [] {
                guard let move = BrowserGettingStartedMove(rawValue: name) else {
                    throw Failure(description: "No everyday move is named \(name)")
                }
                moves.record(move)
            }
            shell.openGettingStarted()
            if let name = arguments["move"] as? String {
                guard let move = BrowserGettingStartedMove(rawValue: name) else {
                    throw Failure(description: "No everyday move is named \(name)")
                }
                moves.requestedMove = move
            }
            return ["done": moves.done.map(\.rawValue).sorted()]
        }

        /// Completes the tour's answer step as copying its answer does, without
        /// writing to the pasteboard: the Command Bar is open on the guide and
        /// shows a calculation or conversion.
        func completeTourAnswer() throws -> [String: Any] {
            guard let tour = try context().chrome.gettingStartedTour, tour.isShowingGuide, tour.step == .answer,
                tour.isCommandBarPresented
            else { throw Failure(description: "The tour is not on its answer in an open Command Bar") }
            tour.copiedCard(.conversion)
            return ["step": tour.step.rawValue]
        }

        /// Leaves the tour as Browse does with `completed`, or as Skip tour does
        /// without it; an offscreen window never receives Escape.
        func finishTour(_ arguments: [String: Any]) throws -> [String: Any] {
            guard let tour = try context().chrome.gettingStartedTour, tour.isRunning else {
                throw Failure(description: "No tour is running")
            }
            tour.finishBrowsing(completed: arguments["completed"] as? Bool ?? false)
            return ["running": tour.isRunning]
        }

        /// Draws the everyday moves as Getting Started shows them, on `move`,
        /// in a window titled "Everyday Moves" that `snapshotWindow` can draw;
        /// a guide inside a tab sits in a scroll view the snapshot can't reach.
        func showEverydayMoves(_ arguments: [String: Any]) throws -> [String: Any] {
            guard let moves = shell.application?.gettingStartedMoves else {
                throw Failure(description: "The browser is not running")
            }
            let move = (arguments["move"] as? String).flatMap(BrowserGettingStartedMove.init(rawValue:))
            let wide = arguments["wide"] as? Bool ?? true
            return show(
                BrowserGettingStartedMovesStage(
                    moves: moves, selection: .constant(move), runCommand: { _ in true }, compact: !wide
                )
                .padding(OdeSpacing.large)
                .background(OdeBrandTheme.canvas),
                titled: "Everyday Moves", width: wide ? 960 : 480)
        }
    }

#endif
