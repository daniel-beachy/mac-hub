import Foundation
import notify

/// The one setting the helper reads: the keep-awake switch.
/// Stored in the app's preferences domain so both processes see the same value.
public enum Settings {
    static let keepAwakeKey = "keepAwakeEnabled"

    /// On unless switched off.
    public static var keepAwakeEnabled: Bool {
        let domain = MacHubIDs.bundleID as CFString
        CFPreferencesAppSynchronize(domain)
        let value = CFPreferencesCopyAppValue(keepAwakeKey as CFString, domain)
        return (value as? Bool) ?? true
    }

    public static func setKeepAwakeEnabled(_ on: Bool) {
        let domain = MacHubIDs.bundleID as CFString
        CFPreferencesSetAppValue(keepAwakeKey as CFString, NSNumber(value: on), domain)
        CFPreferencesAppSynchronize(domain)
        notify_post(MacHubIDs.settingsChangedNotification)
    }
}
