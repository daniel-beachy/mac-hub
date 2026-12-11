import AlertKit
import AppKit
import KeepAwakeKit
import os
import RecorderKit
import UserNotifications

/// Watches the alerts folder and turns each file into a macOS notification that opens
/// its link when clicked. Every alert is also recorded, so the menu can list it later.
@MainActor
final class AlertCenter: NSObject {
    nonisolated static var folder: URL { Paths.dataFolder.appending(path: "alerts", directoryHint: .isDirectory) }
    static let testLink = URL(string: "https://github.com/daniel-beachy/mac-hub/blob/main/docs/ALERTS.md")!

    let inbox = AlertInbox(folder: AlertCenter.folder)
    private let log = Logger(subsystem: MacHubIDs.logSubsystem, category: "alerts")
    private let recorder: Recorder
    private var watcher: DispatchSourceFileSystemObject?
    private var scanScheduled = false
    /// Files that couldn't be moved out of the folder, so they aren't shown again and again.
    private var stuck: Set<String> = []
    private(set) var started = false
    private(set) var startError: String?
    private(set) var permission: UNAuthorizationStatus = .notDetermined
    var onChange: (() -> Void)?

    init(recorder: Recorder) {
        self.recorder = recorder
    }

    /// Set early, so a click is handled even when the notification launched the app.
    func becomeNotificationDelegate() {
        UNUserNotificationCenter.current().delegate = self
    }

    func start() {
        guard !started else { return }
        started = true
        do {
            try inbox.ensureFolders()
        } catch {
            startError = error.localizedDescription
            log.error("Couldn't create the alerts folder: \(error.localizedDescription, privacy: .public)")
            return
        }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { [weak self] granted, _ in
            Task { @MainActor in
                self?.log.notice("Notifications allowed: \(granted, privacy: .public)")
                self?.checkPermission()
            }
        }
        watch()
        scan()
    }

    func checkPermission() {
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            let status = settings.authorizationStatus
            Task { @MainActor in
                guard let self, self.permission != status else { return }
                self.permission = status
                self.onChange?()
            }
        }
    }

    var notificationsOff: Bool { permission == .denied }

    // MARK: Watching

    /// A kqueue watch on the folder: any file added, renamed or removed wakes it. No polling.
    private func watch() {
        watcher?.cancel()
        watcher = nil
        let fd = open(inbox.folder.path, O_EVTONLY)
        guard fd >= 0 else {
            log.error("Couldn't watch the alerts folder (errno \(errno))")
            return
        }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .delete, .rename], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let watcher = self.watcher else { return }
                if !watcher.data.isDisjoint(with: [.delete, .rename]) {
                    // The folder itself was moved or deleted: make a new one and watch that.
                    self.log.notice("The alerts folder went away; recreating it")
                    try? self.inbox.ensureFolders()
                    self.watch()
                }
                self.scheduleScan(after: 0.3)
            }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        watcher = source
    }

    private func scheduleScan(after delay: TimeInterval) {
        guard !scanScheduled else { return }
        scanScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.scanScheduled = false
            self.scan()
        }
    }

    private func scan() {
        var waiting = false
        for url in inbox.pending() where !stuck.contains(url.path) {
            switch inbox.read(url) {
            case .wait: waiting = true
            case .reject(let reason): reject(url, reason)
            case .ready(let alert, let written):
                if let link = alert.link, !Self.canOpen(link) {
                    reject(url, "No app on this Mac opens \"\(link.scheme ?? "")\" links, so a click would do nothing.")
                } else {
                    deliver(alert, file: url, written: written)
                }
            }
        }
        if waiting { scheduleScan(after: 2) }
    }

    // MARK: Delivering

    private func deliver(_ alert: Alert, file: URL, written: Date) {
        let archived: URL
        do {
            archived = try inbox.archive(file, to: .sent)
        } catch {
            // Showing it without moving it would show it again at every scan.
            stuck.insert(file.path)
            recorder.note(.warning, "Couldn't move the alert file \(file.lastPathComponent) out of the alerts folder, so it wasn't shown",
                          ["file": .string(file.lastPathComponent), "error": .string(error.localizedDescription)])
            return
        }

        let content = UNMutableNotificationContent()
        content.title = alert.title
        if let summary = alert.summary { content.body = summary }
        var subtitle = [String]()
        if let source = alert.source { subtitle.append(AlertFormat.displaySource(source)) }
        if Date().timeIntervalSince(written) > 120 {
            subtitle.append("written \(written.formatted(date: .abbreviated, time: .shortened))")
        }
        content.subtitle = subtitle.joined(separator: " · ")
        content.sound = .default
        if let source = alert.source { content.threadIdentifier = source }
        if let link = alert.link { content.userInfo = ["link": link.absoluteString] }

        let identifier = alert.id.map { "alert.\($0)" } ?? "alert.\(UUID().uuidString)"
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        let title = alert.title
        UNUserNotificationCenter.current().add(request) { [weak self] error in
            guard let error else { return }
            let message = error.localizedDescription
            Task { @MainActor in
                self?.log.error("Couldn't show an alert: \(message, privacy: .public)")
                self?.recorder.note(.warning, "Couldn't show the alert \"\(title)\": \(message)")
            }
        }

        var details: Details = ["title": .string(alert.title), "file": .string(archived.lastPathComponent)]
        if let summary = alert.summary { details["summary"] = .string(summary) }
        if let link = alert.link { details["link"] = .string(link.absoluteString) }
        if let source = alert.source { details["source"] = .string(source) }
        if notificationsOff { details["shown"] = .bool(false) }
        let from = alert.source.map { " (\($0))" } ?? ""
        recorder.note(.alert, "Alert\(from): \(alert.title)", details)
        log.notice("Showed an alert from \(alert.source ?? "unknown", privacy: .public)")
        checkPermission()
    }

    private func reject(_ url: URL, _ reason: String) {
        do {
            try inbox.archive(url, to: .rejected, reason: reason)
        } catch {
            stuck.insert(url.path)
        }
        log.notice("Rejected \(url.lastPathComponent, privacy: .public): \(reason, privacy: .public)")
        recorder.note(.warning, "Rejected the alert file \(url.lastPathComponent): \(reason)",
                      ["file": .string(url.lastPathComponent), "reason": .string(reason)])
    }

    /// Goes through the folder like any job's alert, so it tests the whole path.
    func sendTestAlert() {
        let alert = Alert(title: "Mac Hub test alert",
                          summary: "Click to open the alert docs. If they opened, alerts work.",
                          link: Self.testLink, source: "Mac Hub")
        do {
            try inbox.write(alert)
        } catch {
            log.error("Couldn't write a test alert: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// True if some app on this Mac handles the link (or the file exists).
    nonisolated static func canOpen(_ url: URL) -> Bool {
        if url.isFileURL { return FileManager.default.fileExists(atPath: url.path) }
        return NSWorkspace.shared.urlForApplication(toOpen: url) != nil
    }

    static func openLink(_ link: String) {
        guard let url = try? AlertFormat.validateLink(link) else { return }
        NSWorkspace.shared.open(url)
    }
}

extension AlertCenter: UNUserNotificationCenterDelegate {
    /// Show banners even when Mac Hub counts as the active app.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let clicked = response.actionIdentifier == UNNotificationDefaultActionIdentifier
        if clicked, let link = response.notification.request.content.userInfo["link"] as? String {
            Task { @MainActor in AlertCenter.openLink(link) }
        }
        completionHandler()
    }
}
