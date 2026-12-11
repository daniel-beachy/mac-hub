import AppKit
import RecorderKit

// `MacHub --timeline [hours]` prints the recorder's timeline (default 24 hours) and exits.
if let flag = CommandLine.arguments.firstIndex(of: "--timeline") {
    let hours = CommandLine.arguments.dropFirst(flag + 1).first.flatMap(Double.init) ?? 24
    do {
        let store = try RecorderStore(url: Recorder.databaseURL)
        print(Recorder.timeline(store: store, hours: hours), terminator: "")
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("Couldn't open the recorder's database: \(error)\n".utf8))
        exit(1)
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
