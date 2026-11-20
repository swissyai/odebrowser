import CloudKit
import Foundation

extension BrowserCloudSyncController {
    convenience init(
        core: OdeCore,
        configuration: BrowserCloudSyncConfiguration? = .configured(),
        defaults: UserDefaults? = nil,
        enabledKey: String = UserDefaultsBrowserCloudSyncPreferences.defaultEnabledKey
    ) {
        if defaults == nil,
            BrowserLaunchEnvironment.current.requiresIsolation
        {
            self.init(
                core: core,
                configuration: nil,
                preferences: InMemoryBrowserCloudSyncPreferences(),
                remoteService: nil,
                transportFactory: nil,
                hasEntitlement: false
            )
            return
        }
        let defaults = defaults ?? .standard
        let preferences = UserDefaultsBrowserCloudSyncPreferences(
            defaults: defaults,
            enabledKey: enabledKey
        )
        let remoteService = configuration.map {
            CloudKitBrowserCloudSyncRemoteService(configuration: $0)
        }
        let transportFactory = configuration.map {
            CloudKitBrowserCloudSyncTransportFactory(
                configuration: $0,
                core: core
            )
        }
        let hasEntitlement =
            configuration.map {
                CloudKitBrowserCloudSyncRemoteService.currentProcessContainsContainer($0.containerIdentifier)
            } ?? false
        self.init(
            core: core,
            configuration: configuration,
            preferences: preferences,
            legacyState: .production(defaults: defaults),
            remoteService: remoteService,
            transportFactory: transportFactory,
            hasEntitlement: hasEntitlement
        )
        observeAccountChanges(named: .CKAccountChanged)
    }
}
