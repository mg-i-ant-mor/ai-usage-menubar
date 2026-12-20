import Foundation

@MainActor
final class AppServices {
    let preferences: AppPreferences
    let store: UsageStore
    let launchAtLogin: LaunchAtLoginController
    let updateController: UpdateController
    let sharing: UsageSharingController
    let notifications: UsageNotificationController

    init(startingUpdater: Bool = true, defaults: UserDefaults = .standard) {
        let preferences = AppPreferences(defaults: defaults)
        self.preferences = preferences
        store = UsageStore(
            refreshInterval: preferences.refreshInterval,
            trackedProviderIDs: preferences.trackedProviderIDs,
            // The test host starts without the updater and must not touch the real history.
            usageHistory: startingUpdater ? UsageHistory() : nil,
            recordsUsageHistory: preferences.recordsUsageHistory
        )
        sharing = UsageSharingController(store: store, preferences: preferences)
        notifications = UsageNotificationController(
            store: store,
            preferences: preferences,
            deliverer: startingUpdater
                ? SystemNotificationDeliverer()
                : NoOpNotificationDeliverer(),
            defaults: defaults
        )
        launchAtLogin = LaunchAtLoginController()
        updateController = UpdateController(startingUpdater: startingUpdater)
    }
}
