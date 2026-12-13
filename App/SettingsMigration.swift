import Foundation

/// Carries the settings saved under the first bundle ID into the permanent one, once.
enum SettingsMigration {
    private static let doneKey = "settingsCarriedFromFirstBundleID"
    static let firstBundleID = "com.meetingrecorder.app"

    /// Writes the new domain whole, because `setPersistentDomain` replaces it.
    static func run(defaults: UserDefaults = .standard, oldDomain: String = firstBundleID, newDomain: String? = Bundle.main.bundleIdentifier) {
        guard let newDomain, !newDomain.isEmpty, newDomain != oldDomain else { return }
        var new = defaults.persistentDomain(forName: newDomain) ?? [:]
        guard new[doneKey] as? Bool != true else { return }
        let old = defaults.persistentDomain(forName: oldDomain) ?? [:]
        for key in Core.settingsToCopy(oldKeys: Array(old.keys), newKeys: Array(new.keys), alreadyDone: false) { new[key] = old[key] }
        new[doneKey] = true
        defaults.setPersistentDomain(new, forName: newDomain)
    }
}
