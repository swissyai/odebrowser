#if DEBUG || ODE_REVIEW_BUILD

    import AppKit
    import SwiftUI

    /// The harness's setup commands: hold first-run setup on a page and move
    /// through it as its buttons do, and draw the import stage and the
    /// Keychain page, without reading any other browser's data.
    extension BrowserMacHarness {
        // MARK: - Actions - Held setup

        /// Shows the held first-run setup's page `step`, as its buttons reach it.
        func showSetupStep(_ arguments: [String: Any]) throws -> [String: Any] {
            let flow = try held()
            if let name = arguments["step"] as? String {
                guard let step = SetupStep.named(name) else {
                    throw Failure(description: "No setup step is named \(name)")
                }
                flow.show(step)
            }
            return ["step": flow.step.name, "entry": flow.request.entryPoint.name]
        }

        /// Presses the held page's Continue or Back, which go where the core
        /// says from the page shown, the import page's Continue without
        /// importing (`skipImport`), which reads no browser, its Continue with
        /// browsers chosen (`continueImport`), the review's Import
        /// (`importReviewed`), the last page's Open Ode (`openOde`), or Skip
        /// setup (`skipSetup`).
        func pressSetupControl(_ arguments: [String: Any]) throws -> [String: Any] {
            let flow = try held()
            let name = arguments["control"] as? String ?? ""
            let target: SetupStep?
            switch name {
            case "continue": target = flow.state?.nextStep
            case "back": target = flow.state?.backStep
            case "skipImport":
                flow.continueWithoutImporting()
                return ["step": flow.step.name]
            case "continueImport":
                flow.continueImportQueue()
                return ["step": flow.step.name]
            case "importReviewed":
                flow.commitReviewedImport()
                return ["step": flow.step.name]
            case "openOde":
                guard let openHeldSetup else { throw Failure(description: "No setup is held to open Ode from") }
                openHeldSetup()
                return ["step": flow.step.name]
            case "skipSetup":
                guard let skipHeldSetup, flow.prepareToSkipToEnd() else {
                    throw Failure(description: "Setup cannot be skipped now")
                }
                skipHeldSetup()
                return ["step": flow.step.name]
            default: throw Failure(description: "No setup control is named \(name)")
            }
            guard let target else { throw Failure(description: "\(name) leads nowhere from \(flow.step.name)") }
            flow.show(target)
            return ["step": flow.step.name]
        }

        private func held() throws -> BrowserOnboardingFlow {
            guard let heldSetup else {
                throw Failure(description: "No setup is held; launch with \(Self.holdSetupKey)=1")
            }
            return heldSetup
        }

        // MARK: - Actions - Keychain page

        /// Draws the page setup shows before macOS asks for `browser`'s
        /// Keychain key, on setup's stage, in a window titled "Keychain".
        func showKeychainPage(_ arguments: [String: Any]) -> [String: Any] {
            let width = arguments["width"] as? Double ?? 1440
            let height = arguments["height"] as? Double ?? 900
            return show(
                BrowserOnboardingStage(step: .review, branding: nil) {
                    BrowserOnboardingKeychainPage(
                        browserTitle: arguments["browser"] as? String ?? "Arc",
                        bringsPasswords: arguments["passwords"] as? Bool ?? true,
                        unlocksSignIns: arguments["signIns"] as? Bool ?? false,
                        wasRefused: arguments["refused"] as? Bool ?? false, isImporting: false,
                        back: {}, continueImport: {}, importWithoutSecrets: {})
                }
                .tint(OdeBrandTheme.accent)
                .frame(width: width, height: height),
                titled: "Keychain", width: width, height: height, padding: 0)
        }

        // MARK: - Actions - Import stage

        /// Shows the import stage in a window titled "Import Stage", bringing
        /// the window's Spaces as if from `source`, drawn still `time` seconds
        /// in, and done with `passwords` passwords when `done` says.
        func showImportStage(_ arguments: [String: Any]) throws -> [String: Any] {
            let browser = try context().browser
            let time = arguments["time"] as? Double ?? 0.8
            let passwords = arguments["passwords"] as? Int ?? 0
            let stage = BrowserOnboardingImportStage(
                sourceTitle: arguments["source"] as? String ?? "Arc", sourceIcon: nil,
                favicons: browser.core.state.favicons, spaces: browser.spaceModels, passwordCount: passwords,
                readsKeychain: arguments["reading"] as? Bool ?? false,
                leftOut: [], keepsArcKeys: arguments["keepsArcKeys"] as? Bool ?? false,
                startedAt: Date().addingTimeInterval(-time))
            if arguments["done"] as? Bool == true { stage.finish(passwords: passwords) }
            return show(
                BrowserOnboardingImportStageView(stage: stage, frozenTime: time)
                    .frame(width: 880, height: 600),
                titled: "Import Stage", width: 912)
        }
    }

#endif
