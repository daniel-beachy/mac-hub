import AppKit
import KeepAwakeKit
import notify
import os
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

    /// The menu lines that change while the menu is open, so they can be updated in place.
    private struct LiveItems {
        let toggle, summary, conditions, helper: NSMenuItem
        let detail: NSMenuItem?
        let shape: String
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if anotherInstanceIsRunning() {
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
        registerLoginItemOnFirstLaunch()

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

    private func anotherInstanceIsRunning() -> Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: MacHubIDs.bundleID).contains {
            $0 != NSRunningApplication.current
                && $0.executableURL?.lastPathComponent == MacHubIDs.appExecutableName
        }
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

    /// Starts at login by default, but only switched on once: after that the menu
    /// item (or System Settings) is the user's choice.
    private func registerLoginItemOnFirstLaunch() {
        let key = "didRegisterLoginItemOnce"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        do {
            try SMAppService.mainApp.register()
            UserDefaults.standard.set(true, forKey: key)
        } catch {
            log.error("Couldn't add Mac Hub to login items: \(error.localizedDescription, privacy: .public)")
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

        let login = NSMenuItem(title: "Start Mac Hub at Login", action: #selector(toggleLoginItem(_:)), keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)

        let folder = NSMenuItem(title: "Open Data Folder", action: #selector(openDataFolder), keyEquivalent: "")
        folder.target = self
        menu.addItem(folder)
        menu.addItem(.separator())

        let about = NSMenuItem(title: "About Mac Hub", action: #selector(showAbout), keyEquivalent: "")
        about.target = self
        menu.addItem(about)
        let quit = NSMenuItem(title: "Quit Mac Hub", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        quit.toolTip = "Keep-awake keeps working while the menu is closed."
        menu.addItem(quit)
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

    @objc private func toggleLoginItem(_ sender: NSMenuItem) {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            showError("Couldn't change the login item", error)
        }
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
