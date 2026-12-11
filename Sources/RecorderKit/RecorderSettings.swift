import Foundation

/// The recorder's settings, kept in the app's preferences domain (never in the repo).
///
///     defaults write io.github.daniel-beachy.machub watchedDrives -array "Drive Name"
public enum RecorderSettings {
    static let domainName = "io.github.daniel-beachy.machub"

    /// Volume names whose mounts, ejects and disconnections are flagged.
    public static var watchedDrives: [String] {
        let domain = domainName as CFString
        CFPreferencesAppSynchronize(domain)
        return (CFPreferencesCopyAppValue("watchedDrives" as CFString, domain) as? [String]) ?? []
    }
}
