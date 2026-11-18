import Foundation

struct BrowserLaunchEnvironment: Equatable, Sendable {
    /// Opens the launch's windows without taking focus, for a tool that
    /// starts Ode in the background.
    let launchesInBackground: Bool
    let explicitlyRequiresIsolation: Bool
    let persistentIsolationID: String?
    let isolatedCloudSyncID: String?
    let requestsIsolatedCloudSync: Bool
    let resetsSession: Bool
    let presentsShowcaseSession: Bool
    /// An isolated launch opens a session whose Work Space leads two
    /// Sub-Spaces, for reviewing groups.
    let presentsSubSpacesSession: Bool
    let usesInMemoryCredentialVault: Bool
    let forcesOnboardingWelcome: Bool
    let forcesMacOnboardingSetup: Bool
    let forcesMobileOnboardingSetup: Bool
    let softwareUpdateWidgetFixture: String?
    let isolatedSoftwareUpdateFeedURL: URL?
    let isXCTestRuntime: Bool
    let isSwiftUIPreviewRuntime: Bool
    /// Whether this launch stays out of the installed profile. The core decides
    /// from the flags above.
    private(set) var requiresIsolation = true
    /// Keeps page and extension web storage in the same privacy class: both
    /// forget, unless a named isolated profile persists both.
    private(set) var usesEphemeralProfileStorage = true
    /// False only under the test runtime.
    private(set) var presentsInstalledApplicationUI = false

    init(
        values: [String: String],
        isXCTestRuntime: Bool,
        isSwiftUIPreviewRuntime: Bool = false
    ) {
        launchesInBackground = Self.isEnabled(.backgroundLaunch, in: values)
        explicitlyRequiresIsolation = Self.isEnabled(.isolatedSession, in: values)
        persistentIsolationID = values[Key.persistentIsolationID.rawValue]
            .flatMap(Self.normalizedIsolationID)
        requestsIsolatedCloudSync = values["ODE_ISOLATED_CLOUD_SYNC_ID"] != nil
        isolatedCloudSyncID = values["ODE_ISOLATED_CLOUD_SYNC_ID"].flatMap { value in
            guard (1...48).contains(value.count),
                value.allSatisfy({
                    $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "-")
                })
            else { return nil }
            return value
        }
        resetsSession = Self.isEnabled(.resetSession, in: values)
        presentsShowcaseSession = Self.isEnabled(.showcaseSession, in: values)
        presentsSubSpacesSession = Self.isEnabled(.subSpacesSession, in: values)
        usesInMemoryCredentialVault = Self.isEnabled(
            .useInMemoryCredentials,
            in: values
        )
        forcesOnboardingWelcome = Self.isEnabled(.showOnboarding, in: values)
        forcesMacOnboardingSetup = Self.isEnabled(.showSetup, in: values)
        forcesMobileOnboardingSetup = Self.isEnabled(
            .forceOnboardingSetup,
            in: values
        )
        softwareUpdateWidgetFixture =
            values[
                Key.softwareUpdateWidgetFixture.rawValue
            ]
        isolatedSoftwareUpdateFeedURL = Self.loopbackSoftwareUpdateFeedURL(
            values[Key.softwareUpdateTestFeedURL.rawValue]
        )
        self.isXCTestRuntime = isXCTestRuntime
        self.isSwiftUIPreviewRuntime = isSwiftUIPreviewRuntime
        // Isolation is decided before any core exists, so the core answers it
        // without an app.
        let plan =
            (try? OdeCore.answer(LaunchIsolation(platform: .current, environment: coreEnvironment)))
            ?? LaunchDecision.unavailable
        requiresIsolation = plan.requiresIsolation
        usesEphemeralProfileStorage = plan.usesEphemeralProfileStorage
        presentsInstalledApplicationUI = plan.presentsInstalledApplicationUI
    }

    /// The preferences domain a named isolated profile persists into.
    ///
    /// Every owner of that profile's state — the browser session, the
    /// credential vault prefix, the extension registry — is addressed through
    /// this one name, so a relaunch with the same
    /// `ODE_ISOLATED_PERSISTENCE_ID` finds all of it again and none of it
    /// lands in the installed app's own domain.
    static func isolatedDefaultsSuiteName(isolationID: String) -> String {
        "\(ProductIdentity.serviceNamespace).isolated.\(isolationID)"
    }

    private static func isEnabled(
        _ key: Key,
        in values: [String: String]
    ) -> Bool {
        values[key.rawValue] == "1"
    }

    private static func normalizedIsolationID(_ rawValue: String) -> String? {
        let normalized = rawValue.lowercased().filter {
            $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-")
        }
        guard !normalized.isEmpty else { return nil }
        return String(normalized.prefix(48))
    }

    /// `value` as an update feed address, when it is an `http` address on
    /// this Mac; nil for anything else.
    static func loopbackSoftwareUpdateFeedURL(_ value: String?) -> URL? {
        guard let value, var components = URLComponents(string: value) else {
            return nil
        }
        let loopbackHosts = ["127.0.0.1", "localhost", "::1"]
        guard
            components.scheme?.lowercased() == "http",
            components.user == nil,
            components.password == nil,
            let host = components.host?.lowercased(),
            loopbackHosts.contains(host),
            !components.path.isEmpty
        else { return nil }
        components.fragment = nil
        return components.url
    }

    private enum Key: String {
        case backgroundLaunch = "ODE_BACKGROUND_LAUNCH"
        case isolatedSession = "ODE_ISOLATED_SESSION"
        case persistentIsolationID = "ODE_ISOLATED_PERSISTENCE_ID"
        case resetSession = "ODE_RESET_SESSION"
        case showcaseSession = "ODE_SHOWCASE_SESSION"
        case subSpacesSession = "ODE_SUBSPACES_SESSION"
        case useInMemoryCredentials = "ODE_USE_IN_MEMORY_CREDENTIALS"
        case showOnboarding = "ODE_SHOW_ONBOARDING"
        case showSetup = "ODE_SHOW_SETUP"
        case forceOnboardingSetup = "ODE_FORCE_ONBOARDING_SETUP"
        case softwareUpdateWidgetFixture = "ODE_UPDATE_WIDGET_FIXTURE"
        case softwareUpdateTestFeedURL = "ODE_UPDATE_TEST_FEED_URL"
    }
}

#if DEBUG || ODE_REVIEW_BUILD
    /// Network activity a launch starts on its own, which a test-harness
    /// launch leaves off so it reaches no server nobody asked for. The harness
    /// sets `ODE_TEST_HARNESS`; a test that needs one of these names it, or
    /// `all`, in `ODE_TEST_HARNESS_NETWORK`, separated by commas.
    enum BrowserHarnessNetwork {
        enum Activity: String, CaseIterable, Sendable {
            /// Looking up the icons of kept tabs no page has loaded.
            case tabIcons
            /// Fetching a site's `/favicon.ico` for a tab or search engine
            /// without an icon.
            case faviconFallback
            /// Downloading filter lists and the scriptlet resources.
            case filterLists
        }

        static func allows(
            _ activity: Activity, environment: [String: String] = ProcessInfo.processInfo.environment
        ) -> Bool {
            guard environment["ODE_TEST_HARNESS"] == "1" else { return true }
            let named = (environment["ODE_TEST_HARNESS_NETWORK"] ?? "").split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
            return named.contains(activity.rawValue) || named.contains("all")
        }
    }
#else
    /// A release build has no test harness, so every launch may start its
    /// own network activity.
    enum BrowserHarnessNetwork {
        enum Activity: Sendable {
            case tabIcons, faviconFallback, filterLists
        }

        @inline(__always)
        static func allows(_: Activity, environment _: [String: String] = [:]) -> Bool { true }
    }
#endif
