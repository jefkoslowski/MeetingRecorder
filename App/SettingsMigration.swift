import Foundation

/// Carries the settings saved under the first bundle ID into the permanent one, once.
enum SettingsMigration {
    private static let doneKey = "settingsCarriedFromFirstBundleID"
    private static let oldDomain = "com.meetingrecorder.app"

    static func run(defaults: UserDefaults = .standard, oldDomain: String = oldDomain) {
        let old = defaults.persistentDomain(forName: oldDomain) ?? [:]
        let new = Bundle.main.bundleIdentifier.flatMap { defaults.persistentDomain(forName: $0) } ?? [:]
        let keys = Core.settingsToCopy(oldKeys: Array(old.keys), newKeys: Array(new.keys), alreadyDone: defaults.bool(forKey: doneKey))
        for key in keys { defaults.set(old[key], forKey: key) }
        defaults.set(true, forKey: doneKey)
    }
}
