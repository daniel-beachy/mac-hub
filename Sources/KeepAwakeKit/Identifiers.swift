import Foundation

/// Names shared by the menu app and the keep-awake helper.
public enum MacHubIDs {
    public static let bundleID = "io.github.daniel-beachy.machub"
    public static let helperLabel = "io.github.daniel-beachy.machub.awake"
    public static let helperPlistName = "io.github.daniel-beachy.machub.awake.plist"
    public static let helperExecutableName = "MacHubAwake"
    public static let appExecutableName = "MacHub"
    public static let logSubsystem = "io.github.daniel-beachy.machub"

    /// Darwin notifications (no payload) between the two processes.
    public static let settingsChangedNotification = "io.github.daniel-beachy.machub.settings-changed"
    public static let helperStateChangedNotification = "io.github.daniel-beachy.machub.awake.state-changed"
}

public enum Paths {
    /// Everything Mac Hub writes lives here, never in the repo.
    public static var dataFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/MacHub", directoryHint: .isDirectory)
    }

    public static func ensureDataFolder() throws {
        try FileManager.default.createDirectory(at: dataFolder, withIntermediateDirectories: true)
    }
}
