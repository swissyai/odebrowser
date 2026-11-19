#if DEBUG || ODE_REVIEW_BUILD
    #if DEBUG
        import AppKit
        import Foundation
        import UniformTypeIdentifiers

        extension BrowserMacHarness {
            static let demoImportKey = "ODE_TEST_HARNESS_DEMO_IMPORT"

            /// The setup flow a harness launch with `ODE_TEST_HARNESS_DEMO_IMPORT`
            /// shows: Arc offered as installed and read as two made-up Spaces
            /// with no passwords or sign-ins, so an import can be walked through
            /// without reading any browser's data or the Keychain.
            static func demoImportFlow(request: BrowserOnboardingRequest, browser: BrowserStore)
                -> BrowserOnboardingFlow?
            {
                guard isRunning, ProcessInfo.processInfo.environment[demoImportKey] == "1" else { return nil }
                return BrowserOnboardingFlow(
                    request: request, browser: browser, sourceDiscovery: HarnessDemoSourceDiscovery(),
                    dataAccessProvider: BrowserOnboardingPreviewDataAccessProvider(),
                    importReader: HarnessDemoImportReader(), importCommitter: HarnessDemoImportCommitter())
            }
        }

        /// Arc, listed as installed, whose detected data is a file of Ode's own
        /// bundle; nothing of Arc's is read.
        @MainActor
        private struct HarnessDemoSourceDiscovery: BrowserInstalledImportSourceDiscovering {
            func installedSources() -> [BrowserInstalledImportSource] {
                let stand = Bundle.main.bundleURL.appending(path: "Contents/Info.plist").path
                return [
                    BrowserInstalledImportSource(
                        application: .arc, applicationURL: URL(fileURLWithPath: "/Applications/Arc.app"),
                        detectedPayload: BrowserDetectedImportPayload(
                            application: .arc,
                            profiles: [ImportProfile(id: "Demo", name: "Demo", bookmarksPath: stand, sessionPath: nil)]),
                        icon: NSWorkspace.shared.icon(for: .applicationBundle))
                ]
            }
        }

        /// Reads two made-up Spaces, whatever it is handed.
        private struct HarnessDemoImportReader: BrowserOnboardingImportReading {
            func read(_ payload: BrowserDetectedImportPayload) async throws -> BrowserOnboardingImportReadOutput {
                let spaces = await MainActor.run {
                    BrowserStore(seed: SessionState.Seed(spaces: Self.spaces)).snapshot.spaces
                }
                return BrowserOnboardingImportReadOutput(payload: payload, imported: spaces, passwordCandidates: [])
            }

            @MainActor private static var spaces: [SpaceState.Seed] {
                func tab(_ title: String, _ address: String, _ placement: TabPlacement) -> TabState.Seed {
                    TabState.Seed(title: title, url: URL(string: address), placement: placement)
                }
                return [
                    SpaceState.Seed(
                        name: "Studio", symbol: "paintpalette", accent: .indigo,
                        tabs: [
                            tab("Project board", "https://board.example/studio", .pinned),
                            tab("Style notes", "https://notes.example/style", .saved),
                            tab("Reference shots", "https://photos.example/reference", .current),
                        ]),
                    SpaceState.Seed(
                        name: "Home", symbol: "house", accent: .orange,
                        tabs: [
                            tab("Recipes", "https://recipes.example/week", .saved),
                            tab("Trail map", "https://trails.example/ridge", .current),
                        ]),
                ]
            }
        }

        /// Imports the reviewed Spaces into the workspace, with no passwords and
        /// no sign-ins.
        @MainActor
        private struct HarnessDemoImportCommitter: BrowserOnboardingImportCommitting {
            func prepare(
                review: SetupImportReview, payload: BrowserDetectedImportPayload?
            ) async throws -> BrowserOnboardingPreparedImport {
                BrowserOnboardingPreparedImport(passwords: [], bringsSignIns: false)
            }

            func finalize(
                review: SetupImportReview, preparedImport: BrowserOnboardingPreparedImport, browser: BrowserStore
            ) async throws -> BrowserOnboardingImportResult {
                try browser.importReviewedSpaces(images: review.tabImages(from: preparedImport.siteIcons))
                return BrowserOnboardingImportResult(passwords: .empty)
            }
        }
    #else
        extension BrowserMacHarness {
            static func demoImportFlow(request: BrowserOnboardingRequest, browser: BrowserStore)
                -> BrowserOnboardingFlow?
            {
                nil
            }
        }
    #endif
#endif
