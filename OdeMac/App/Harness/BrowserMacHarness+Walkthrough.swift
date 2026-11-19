#if DEBUG || ODE_REVIEW_BUILD

    import AppKit

    /// The harness's walkthrough commands: read where it is and what its keys
    /// show, start it again, skip it, and post key events into the app's own
    /// event queue, where the shell and the walkthrough meet them as they meet
    /// the person's keys.
    extension BrowserMacHarness {
        // MARK: - Actions - Walkthrough

        func walkthroughState() throws -> [String: Any] {
            guard let walkthrough = try context().chrome.walkthrough else {
                throw Failure(description: "The window has no walkthrough")
            }
            let keys: [BrowserWalkthroughKey] = [.command, .option, .enter, .tab, .rightArrow, .character("t")]
            return [
                "running": walkthrough.isRunning,
                "step": walkthrough.step?.rawValue ?? 0,
                "done": walkthrough.state.done,
                "progress": walkthrough.state.progressDescription,
                "answering": walkthrough.isAnswering,
                "surface": walkthrough.showsSurface,
                "disposition": walkthrough.disposition?.rawValue ?? "",
                "held": keys.filter { walkthrough.mirror.held.contains($0) }.map(\.legend),
                "drawnDown": keys.filter { walkthrough.mirror.isDown($0) }.map(\.legend),
                "changes": walkthrough.mirror.changes.map {
                    ["key": $0.key.legend, "down": $0.isDown, "at": $0.at.timeIntervalSince1970]
                },
            ]
        }

        func restartWalkthrough() throws -> [String: Any] {
            guard let walkthrough = try context().chrome.walkthrough else {
                throw Failure(description: "The window has no walkthrough")
            }
            walkthrough.restart()
            return ["step": walkthrough.step?.rawValue ?? 0]
        }

        func skipWalkthrough() throws -> [String: Any] {
            guard let walkthrough = try context().chrome.walkthrough else {
                throw Failure(description: "The window has no walkthrough")
            }
            walkthrough.skip()
            return ["running": walkthrough.isRunning]
        }

        /// Posts one key event for `key` ("command", "t", "enter" or "tab"),
        /// going `down` or up, with Command held when `withCommand` (a request
        /// already names its command under "command"). Answers when it was
        /// posted, in seconds since 1970.
        ///
        /// A key-up or a modifier change goes into the app's own queue, where
        /// the walkthrough's key monitor meets it. A window that is never key
        /// gets no key-down from the queue, so a key-down takes the shell key
        /// monitor's route by hand: the walkthrough sees it first, then the
        /// shortcuts, where Command-T opens the Command Bar as New Tab does.
        func postKey(_ arguments: [String: Any]) throws -> [String: Any] {
            let window = try targetWindow()
            let key = arguments["key"] as? String ?? ""
            let down = arguments["down"] as? Bool ?? true
            let command = arguments["withCommand"] as? Bool ?? false
            guard let event = Self.keyEvent(key: key, down: down, command: command, in: window) else {
                throw Failure(description: "No key named \(key)")
            }
            let postedAt = Date().timeIntervalSince1970
            if event.type == .keyDown {
                try context().chrome.walkthrough?.observeKeyDown(event)
                if key == "t", command {
                    try commands().openNewTab()
                } else if !shell.handleShortcut(event, at: .beforeOdeView) {
                    window.sendEvent(event)
                }
            } else {
                NSApp.postEvent(event, atStart: false)
            }
            return ["postedAt": postedAt]
        }

        static func keyEvent(key: String, down: Bool, command: Bool, in window: NSWindow) -> NSEvent? {
            let flags: NSEvent.ModifierFlags = command ? .command : []
            let specs: [String: (characters: String, code: UInt16)] = [
                "t": ("t", 17), "enter": ("\r", 36), "tab": ("\t", 48),
            ]
            if key == "command" {
                return NSEvent.keyEvent(
                    with: .flagsChanged, location: .zero, modifierFlags: down ? .command : [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 55)
            }
            guard let spec = specs[key] else { return nil }
            return NSEvent.keyEvent(
                with: down ? .keyDown : .keyUp, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: spec.characters, charactersIgnoringModifiers: spec.characters, isARepeat: false,
                keyCode: spec.code)
        }
    }

#endif
