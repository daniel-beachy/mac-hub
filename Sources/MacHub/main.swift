import AlertKit
import AppKit
import RecorderKit

// `MacHub --alert --title T [--summary S] [--link URL] [--source NAME] [--id ID]` drops an
// alert in the alerts folder for the running app to show, then exits. Jobs can also write
// the JSON file themselves; see docs/ALERTS.md.
if CommandLine.arguments.contains("--alert") {
    var fields: [String: String] = [:]
    var args = CommandLine.arguments.dropFirst().makeIterator()
    while let arg = args.next() {
        guard arg.hasPrefix("--"), arg != "--alert" else { continue }
        if let value = args.next() { fields[String(arg.dropFirst(2))] = value }
    }
    do {
        let json = try JSONSerialization.data(withJSONObject: fields)
        let alert = try AlertFormat.parse(json)  // the same checks the app makes
        if let link = alert.link, !AlertCenter.canOpen(link) {
            FileHandle.standardError.write(Data("Couldn't send the alert: no app on this Mac opens \(link.absoluteString)\n".utf8))
            exit(1)
        }
        let url = try AlertInbox(folder: AlertCenter.folder).write(alert)
        print(url.path)
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("Couldn't send the alert: \(error)\n".utf8))
        FileHandle.standardError.write(Data("Usage: MacHub --alert --title T [--summary S] [--link URL] [--source NAME] [--id ID]\n".utf8))
        exit(1)
    }
}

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
