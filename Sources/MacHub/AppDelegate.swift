import AlertKit
import AppKit
import JobKit
import KeepAwakeKit
import notify
import os
import RecorderKit
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let log = Logger(subsystem: MacHubIDs.logSubsystem, category: "app")
    private var statusItem: NSStatusItem?
    private let menu = NSMenu()
    private var lastWake = Date()  // app start counts as a wake for staleness
    private var helperRegistrationError: String?
    private var refreshTimer: Timer?
    private var helperStateToken: Int32 = 0
    private var lastIcon: KeepAwakeStatus.Icon?
    private var menuIsOpen = false
    private var live: LiveItems?
    let recorder = Recorder()
    private lazy var alerts = AlertCenter(recorder: recorder)
    private(set) lazy var jobs = JobWatcher(recorder: recorder, inbox: alerts.inbox)

    /// The menu lines that change while the menu is open, so they can be updated in place.
    private struct LiveItems {
        let toggle, summary, conditions, helper: NSMenuItem
        let detail: NSMenuItem?
        let shape: String
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        alerts.becomeNotificationDelegate()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let others = otherInstances()
        if isLaunchdInstance {
            // A copy opened by hand hands over to the one launchd looks after.
            others.forEach { $0.terminate() }
        } else if !others.isEmpty {
            log.notice("Mac Hub is already running; quitting this copy")
            NSApp.terminate(nil)
            return
        }
        try? Paths.ensureDataFolder()

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        menu.delegate = self
        menu.autoenablesItems = false
        // No fixed menu: a left click opens it, a right click flips the switch.
        item.button?.target = self
        item.button?.action = #selector(statusItemClicked(_:))
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        statusItem = item

        registerHelper()
        recorder.onChange = { [weak self] in self?.refresh() }
        alerts.onChange = { [weak self] in self?.refresh() }
        jobs.onChange = { [weak self] in self?.refresh() }
        if setUpMenuAgent() {
            // launchd is starting its own copy, which will quit this one. Record only
            // if that doesn't happen.
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
                guard let self, self.recorder.store == nil else { return }
                self.log.notice("The launchd copy didn't start; recording from this one")
                self.startRecording()
            }
        } else {
            startRecording()
        }

        notify_register_dispatch(MacHubIDs.helperStateChangedNotification, &helperStateToken, .main) { _ in
            MainActor.assumeIsolated { (NSApp.delegate as? AppDelegate)?.refresh() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                guard let app = NSApp.delegate as? AppDelegate else { return }
                app.lastWake = Date()
                app.refresh()
            }
        }
        // Common modes, so it also fires while the menu is open.
        let timer = Timer(timeInterval: 15, repeats: true) { _ in
            MainActor.assumeIsolated { (NSApp.delegate as? AppDelegate)?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer
        refresh()
        // The helper may take a moment to start after registering.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.refresh() }
    }

    // MARK: Setup

    /// Only the copy that stays running records and shows alerts.
    private func startRecording() {
        recorder.start()
        alerts.start()
        jobs.start()
    }

    private func otherInstances() -> [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: MacHubIDs.bundleID).filter {
            $0 != NSRunningApplication.current
                && $0.executableURL?.lastPathComponent == MacHubIDs.appExecutableName
        }
    }

    /// launchd sets XPC_SERVICE_NAME to the job's label.
    private var isLaunchdInstance: Bool {
        ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] == MacHubIDs.menuAgentLabel
    }

    /// The helper is the point of the app, so it is always registered.
    private func registerHelper() {
        let service = SMAppService.agent(plistName: MacHubIDs.helperPlistName)
        guard service.status != .enabled else { return }
        do {
            try service.register()
            helperRegistrationError = nil
            log.notice("Registered the keep-awake helper")
        } catch {
            helperRegistrationError = error.localizedDescription
            log.error("Couldn't register the keep-awake helper: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// The menu app runs as a launch agent: launchd starts it at login and relaunches
    /// it after a crash, but not after Quit. When this copy was opened by hand, it
    /// (re)loads the agent so launchd starts the copy it looks after, and returns true.
    private func setUpMenuAgent() -> Bool {
        // Milestone 1 used a plain login item; the agent replaces it.
        if SMAppService.mainApp.status == .enabled {
            try? SMAppService.mainApp.unregister()
        }
        guard !isLaunchdInstance else { return false }
        let agent = SMAppService.agent(plistName: MacHubIDs.menuAgentPlistName)
        do {
            if agent.status == .enabled { try agent.unregister() }
            try agent.register()
            log.notice("Loaded the menu app's launch agent; handing over to launchd's copy")
            return true
        } catch {
            log.error("Couldn't load the menu app's launch agent: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    // MARK: Icon

    /// Updates the icon, and the menu too if it's open.
    private func refresh() {
        let status = currentStatus()
        applyIcon(status)
        guard menuIsOpen else { return }
        if let live, live.shape == shape(of: status) {
            updateLiveItems(live, status)
        } else {
            buildMenu(status)
        }
    }

    private func currentStatus() -> KeepAwakeStatus {
        KeepAwakeStatus.gather(lastWake: lastWake, helperRegistrationError: helperRegistrationError)
    }

    private func applyIcon(_ status: KeepAwakeStatus) {
        guard let button = statusItem?.button else { return }
        let (symbol, description): (String, String) = switch status.icon {
        case .awake: ("cup.and.heat.waves.fill", "Mac Hub: a closed lid stays awake")
        case .sleeps: ("cup.and.saucer", "Mac Hub: a closed lid sleeps normally")
        case .problem: ("exclamationmark.triangle", "Mac Hub: the keep-awake helper needs attention")
        }
        if status.icon != lastIcon {
            let image = NSImage(systemSymbolName: symbol, accessibilityDescription: description)
                ?? NSImage(systemSymbolName: "cup.and.saucer", accessibilityDescription: description)
            image?.isTemplate = true
            button.image = image
            lastIcon = status.icon
        }
        button.toolTip = "\(status.summary)\n\(status.helperLine)"
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        alerts.checkPermission()
        let status = currentStatus()
        buildMenu(status)
        applyIcon(status)
    }

    func menuWillOpen(_ menu: NSMenu) { menuIsOpen = true }
    func menuDidClose(_ menu: NSMenu) { menuIsOpen = false }

    /// Which optional items the menu has; if this changes, the menu is rebuilt.
    private func shape(of status: KeepAwakeStatus) -> String {
        "\(status.helperDetail != nil)|\(status.helperService.rawValue)"
    }

    private func updateLiveItems(_ live: LiveItems, _ status: KeepAwakeStatus) {
        live.toggle.state = status.switchOn ? .on : .off
        live.summary.title = status.summary
        live.conditions.title = status.conditions
        live.helper.title = status.helperLine
        live.helper.image = status.helperOK
            ? nil : NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
        if let detail = status.helperDetail { live.detail?.title = detail }
    }

    private func buildMenu(_ status: KeepAwakeStatus) {
        menu.removeAllItems()

        let toggle = NSMenuItem(title: "Keep Awake with Lid Closed on Power",
                                action: #selector(toggleKeepAwake(_:)), keyEquivalent: "")
        toggle.target = self
        toggle.state = status.switchOn ? .on : .off
        toggle.toolTip = "Right-click the menu bar icon to flip this without opening the menu."
        menu.addItem(toggle)

        let summary = info(status.summary)
        let conditions = info(status.conditions)
        menu.addItem(summary)
        menu.addItem(conditions)
        menu.addItem(.separator())

        let helper = info(status.helperLine)
        menu.addItem(helper)
        let detail = status.helperDetail.map(info)
        if let detail { menu.addItem(detail) }
        let live = LiveItems(toggle: toggle, summary: summary, conditions: conditions,
                             helper: helper, detail: detail, shape: shape(of: status))
        updateLiveItems(live, status)
        self.live = live
        if status.helperService == .requiresApproval {
            let open = NSMenuItem(title: "Open Login Items Settings…",
                                  action: #selector(openLoginItems), keyEquivalent: "")
            open.target = self
            menu.addItem(open)
        } else if status.helperService != .enabled {
            let retry = NSMenuItem(title: "Set Up Keep-Awake Helper",
                                   action: #selector(retryHelperRegistration), keyEquivalent: "")
            retry.target = self
            menu.addItem(retry)
        }
        menu.addItem(.separator())

        addRecorderItems()
        addAlertItems()
        addJobItems()
        addBackupItems()

        let folder = NSMenuItem(title: "Open Data Folder", action: #selector(openDataFolder), keyEquivalent: "")
        folder.target = self
        menu.addItem(folder)
        menu.addItem(.separator())

        let about = NSMenuItem(title: "About Mac Hub", action: #selector(showAbout), keyEquivalent: "")
        about.target = self
        menu.addItem(about)
        let quit = NSMenuItem(title: "Quit Mac Hub", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        quit.toolTip = "Mac Hub starts again at the next login. Keep-awake keeps working meanwhile."
        menu.addItem(quit)
    }

    private func addRecorderItems() {
        let recent = NSMenuItem(title: "Recent Events", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        if let previous = recorder.previousShutdown {
            submenu.addItem(info("Previous shutdown: \(previous)"))
            submenu.addItem(.separator())
        }
        let events = recorder.recentEvents(limit: 20)
        if events.isEmpty { submenu.addItem(info("Nothing recorded yet")) }
        for event in events {
            let text = "\(Self.when(event.at))   \(event.summary)"
            let item = info(text.count > 110 ? String(text.prefix(108)) + "…" : text)
            item.toolTip = event.summary
            submenu.addItem(item)
        }
        recent.submenu = submenu
        menu.addItem(recent)

        let copy = NSMenuItem(title: "Copy Timeline for Claude", action: #selector(copyTimeline), keyEquivalent: "")
        copy.target = self
        copy.toolTip = "Copies the last 24 hours as plain text."
        menu.addItem(copy)

        if let error = recorder.startError {
            let item = info("Recorder isn't running: \(error)")
            item.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
            menu.addItem(item)
        } else {
            let size = ByteCountFormatter.string(fromByteCount: recorder.sizeOnDisk, countStyle: .file)
            let since = recorder.recordingSince.map { ", recording since \($0.formatted(date: .abbreviated, time: .omitted))" } ?? ""
            menu.addItem(info("Recorder: \(size)\(since)"))
        }
    }

    private func addAlertItems() {
        let recent = NSMenuItem(title: "Recent Alerts", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        // All alerts are kept; the menu shows the newest 10, and older ones by day.
        let events = recorder.recent(.alert, limit: 310)
        if events.isEmpty { submenu.addItem(info("No alerts yet")) }
        for event in events.prefix(10) { submenu.addItem(alertItem(event, dated: true)) }
        if events.count > 10 {
            let older = NSMenuItem(title: "Older Alerts", action: nil, keyEquivalent: "")
            let olderMenu = NSMenu()
            olderMenu.autoenablesItems = false
            var lastDay: Date?
            for event in events.dropFirst(10) {
                let day = Calendar.current.startOfDay(for: event.at)
                if day != lastDay {
                    if lastDay != nil { olderMenu.addItem(.separator()) }
                    olderMenu.addItem(info(day.formatted(.dateTime.weekday(.wide).month(.wide).day().year())))
                    lastDay = day
                }
                olderMenu.addItem(alertItem(event, dated: false))
            }
            older.submenu = olderMenu
            submenu.addItem(older)
        }
        submenu.addItem(.separator())
        let test = NSMenuItem(title: "Send a Test Alert", action: #selector(sendTestAlert), keyEquivalent: "")
        test.target = self
        test.isEnabled = alerts.started && alerts.startError == nil
        submenu.addItem(test)
        let folder = NSMenuItem(title: "Open Alerts Folder", action: #selector(openAlertsFolder), keyEquivalent: "")
        folder.target = self
        submenu.addItem(folder)
        recent.submenu = submenu
        menu.addItem(recent)

        if let error = alerts.startError {
            let item = info("Alerts aren't running: \(error)")
            item.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
            menu.addItem(item)
        } else if alerts.notificationsOff {
            let item = NSMenuItem(title: "Turn On Notifications for Mac Hub…",
                                  action: #selector(openNotificationSettings), keyEquivalent: "")
            item.target = self
            item.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
            item.toolTip = "Alerts still arrive and are listed under Recent Alerts, but no banners show."
            menu.addItem(item)
        }
    }

    private func addJobItems() {
        guard jobs.started else { return }
        let bad = jobs.badCount
        let title: String
        if jobs.lastCheck == nil { title = "Jobs: checking…" }
        else if jobs.verdicts.isEmpty { title = "Jobs: not watched yet" }
        else if bad == 0 { title = "Jobs: all fine" }
        else { title = bad == 1 ? "Jobs: 1 needs a look" : "Jobs: \(bad) need a look" }
        let top = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        if bad > 0 || !jobs.listProblems.isEmpty {
            top.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
        }
        let submenu = NSMenu()
        submenu.autoenablesItems = false

        let order: [JobState: Int] = [.bad: 0, .paused: 2, .unchecked: 3, .ok: 4]
        let sorted = jobs.verdicts.enumerated().sorted {
            let a = (order[$0.element.state] ?? 5) + ($0.element.unlisted ? 1 : 0)
            let b = (order[$1.element.state] ?? 5) + ($1.element.unlisted ? 1 : 0)
            return a != b ? a < b : $0.offset < $1.offset
        }.map(\.element)
        var shownUnlistedHeader = false
        for verdict in sorted {
            if verdict.unlisted && !shownUnlistedHeader {
                if submenu.numberOfItems > 0 { submenu.addItem(.separator()) }
                submenu.addItem(info("Not in the jobs list"))
                shownUnlistedHeader = true
            } else if !verdict.unlisted && shownUnlistedHeader {
                submenu.addItem(.separator())
                shownUnlistedHeader = false
            }
            submenu.addItem(jobItem(verdict))
        }
        for problem in jobs.listProblems {
            let item = info(problem)
            item.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
            submenu.addItem(item)
        }
        submenu.addItem(.separator())
        if let checked = jobs.lastCheck {
            submenu.addItem(info("Checked \(Self.when(checked)), every 5 minutes"))
        }
        let check = NSMenuItem(title: "Check Now", action: #selector(checkJobsNow), keyEquivalent: "")
        check.target = self
        submenu.addItem(check)
        if jobs.jobsFile != nil {
            let open = NSMenuItem(title: "Open the Jobs List", action: #selector(openJobsList), keyEquivalent: "")
            open.target = self
            submenu.addItem(open)
        }
        let choose = NSMenuItem(title: "Choose the Jobs List…", action: #selector(chooseJobsList), keyEquivalent: "")
        choose.target = self
        submenu.addItem(choose)
        top.submenu = submenu
        menu.addItem(top)
    }

    /// One line per backup in the jobs list (rows with a `backup` or `timemachine` check).
    private func addBackupItems() {
        let backups = jobs.verdicts.filter { $0.backupSummary != nil }
        guard !backups.isEmpty else { return }
        let bad = backups.filter { $0.state == .bad }.count
        let top = NSMenuItem(title: bad == 0 ? "Backups: all fine" : bad == 1 ? "Backups: 1 needs a look" : "Backups: \(bad) need a look",
                             action: nil, keyEquivalent: "")
        if bad > 0 { top.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil) }
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        for verdict in backups {
            let item = jobItem(verdict)
            if verdict.problems.isEmpty, let summary = verdict.backupSummary {
                item.title = "\(verdict.name)  —  \(summary)"
            }
            submenu.addItem(item)
        }
        top.submenu = submenu
        menu.addItem(top)
    }

    private func jobItem(_ verdict: JobVerdict) -> NSMenuItem {
        var text = verdict.name
        if let first = verdict.problems.first { text += "  —  \(first)" }
        else if verdict.state == .paused { text += "  —  paused" }
        if text.count > 100 { text = String(text.prefix(98)) + "…" }
        let item = NSMenuItem(title: text, action: nil, keyEquivalent: "")
        let symbol = switch verdict.state {
        case .bad: "exclamationmark.triangle"
        case .paused: "pause.circle"
        case .unchecked: "questionmark.circle"
        case .ok: "checkmark.circle"
        }
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: verdict.state.rawValue)
        item.toolTip = (verdict.problems + verdict.notes).joined(separator: "\n")
        if let link = verdict.link {
            item.action = #selector(openAlertLink(_:))
            item.target = self
            item.representedObject = link.absoluteString
        } else {
            item.isEnabled = verdict.state == .bad
        }
        return item
    }

    private func alertItem(_ event: RecordedEvent, dated: Bool) -> NSMenuItem {
        let title = event.details["title"]?.string ?? event.summary
        let source = event.details["source"]?.string.map { "\(AlertFormat.displaySource($0)): " } ?? ""
        let when = dated ? Self.when(event.at) : event.at.formatted(date: .omitted, time: .shortened)
        var text = "\(when)   \(source)\(title)"
        if text.count > 90 { text = String(text.prefix(88)) + "…" }
        let item = NSMenuItem(title: text, action: nil, keyEquivalent: "")
        item.toolTip = [title, event.details["summary"]?.string].compactMap { $0 }.joined(separator: "\n")
        if let link = event.details["link"]?.string {
            item.action = #selector(openAlertLink(_:))
            item.target = self
            item.representedObject = link
        } else {
            item.isEnabled = false
        }
        return item
    }

    private static func when(_ date: Date) -> String {
        Calendar.current.isDateInToday(date)
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }

    private func info(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    // MARK: Actions

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        let rightClick = event?.type == .rightMouseUp
            || (event?.type == .leftMouseUp && event?.modifierFlags.contains(.control) == true)
        if rightClick {
            flipKeepAwake(from: "a right click")
            return
        }
        guard let statusItem else { return }
        statusItem.menu = menu
        sender.performClick(nil)  // opens the menu and returns when it closes
        statusItem.menu = nil
    }

    @objc private func toggleKeepAwake(_ sender: NSMenuItem) {
        flipKeepAwake(from: "the menu")
    }

    private func flipKeepAwake(from source: String) {
        let on = !Settings.keepAwakeEnabled
        Settings.setKeepAwakeEnabled(on)
        log.notice("Keep-awake switch turned \(on ? "on" : "off", privacy: .public) from \(source, privacy: .public)")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.refresh() }
    }

    @objc private func copyTimeline() {
        let text = recorder.timeline(hours: 24)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        log.notice("Copied the timeline (\(text.count) characters)")
    }

    @objc private func openAlertLink(_ sender: NSMenuItem) {
        guard let link = sender.representedObject as? String else { return }
        AlertCenter.openLink(link)
    }

    @objc private func sendTestAlert() {
        alerts.sendTestAlert()
    }

    @objc private func openAlertsFolder() {
        try? alerts.inbox.ensureFolders()
        NSWorkspace.shared.open(AlertCenter.folder)
    }

    @objc private func checkJobsNow() {
        jobs.checkNow()
    }

    @objc private func openJobsList() {
        if let file = jobs.jobsFile { NSWorkspace.shared.open(file) }
    }

    @objc private func chooseJobsList() {
        let panel = NSOpenPanel()
        panel.message = "Choose the Markdown file that lists the Mac's background jobs."
        panel.allowedContentTypes = [.init(filenameExtension: "md") ?? .plainText, .plainText]
        panel.canChooseDirectories = false
        if let file = jobs.jobsFile { panel.directoryURL = file.deletingLastPathComponent() }
        NSApp.activate()
        if panel.runModal() == .OK, let url = panel.url { jobs.jobsFile = url }
    }

    @objc private func openNotificationSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(MacHubIDs.bundleID)")!
        NSWorkspace.shared.open(url)
    }

    @objc private func retryHelperRegistration() {
        registerHelper()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.refresh() }
    }

    @objc private func openLoginItems() {
        SMAppService.openSystemSettingsLoginItems()
    }

    @objc private func openDataFolder() {
        try? Paths.ensureDataFolder()
        NSWorkspace.shared.open(Paths.dataFolder)
    }

    @objc private func showAbout() {
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(options: [
            .credits: NSAttributedString(
                string: "Keeps the Mac awake with the lid closed while it's on power. "
                    + "The keep-awake helper runs on its own, so it keeps working while this menu is closed."),
        ])
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    private func showError(_ message: String, _ error: Error) {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = error.localizedDescription
        NSApp.activate()
        alert.runModal()
    }
}
