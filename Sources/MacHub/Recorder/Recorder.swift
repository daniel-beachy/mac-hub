import AppKit
import IOKit.ps
import KeepAwakeKit
import Network
import notify
import os
import RecorderKit

/// The diagnostics recorder. Runs inside the menu app, writes to
/// `~/Library/Application Support/MacHub/recorder.sqlite`, and keeps everything.
@MainActor
final class Recorder {
    private let log = Logger(subsystem: MacHubIDs.logSubsystem, category: "recorder")
    private(set) var store: RecorderStore?
    private(set) var startError: String?
    /// The previous shutdown, in a few words, for the menu.
    private(set) var previousShutdown: String?
    /// Called after anything is recorded, so the menu can refresh.
    var onChange: (() -> Void)?

    static var databaseURL: URL { Paths.dataFolder.appendingPathComponent("recorder.sqlite") }
    static var reportsFolder: URL { Paths.dataFolder.appendingPathComponent("reports") }
    static var powerLogsFolder: URL { Paths.dataFolder.appendingPathComponent("powerlogs") }

    private let boot = RecorderProbes.bootTime()
    private var tracker = DriveTracker(watchedNames: RecorderSettings.watchedDrives)
    private let powerWatcher = SystemPowerWatcher()
    private let driveWatcher = DriveWatcher()
    private var pathMonitor: NWPathMonitor?
    private var timers: [Timer] = []
    private var observers: [NSObjectProtocol] = []
    private var powerSourceLoop: CFRunLoopSource?
    private var helperToken: Int32 = 0

    private var lastSleepAt: Date?
    private var lastWakeAt: Date?
    /// macOS's sleep cycle ID when the last sleep began, to tell a sleep cut short.
    private var sleepCycleAtSleep: String?
    /// Whether the last "going to sleep" was really a dark wake (on power, sleep held off).
    private var sleepWasDarkWake = false
    /// The last real sleep and wake, leaving out dark wakes, for telling why a drive went away.
    private var driveSleepAt: Date?
    private var driveWakeAt: Date?
    private var screenLocked = false
    private var powerOffAt: Date?
    private var lastLid: Bool?
    private var lastCapabilities: Int?
    private var lastPower: PowerSource?
    private var lastChargerWatts: Double?
    private var lastThermal: ThermalLevel?
    private var lastHolding: Bool?
    private var lastHolders: [String] = []
    private var lastNetwork: String?
    private var lastBeatAt: Date?
    private var drivesReady = false
    private var batteryLidSince: Date?
    private var warnedBatteryLid = false
    private var collectingLogs = false
    private var archiving = false
    private var holds = HoldTracker()
    /// When each app last quit, to tell an updater's relaunch from an ordinary one.
    private var lastQuit: [String: Date] = [:]

    // MARK: Start

    func start() {
        do {
            try Paths.ensureDataFolder()
            store = try RecorderStore(url: Self.databaseURL)
        } catch {
            startError = String(describing: error)
            log.error("Recorder couldn't open its database: \(String(describing: error), privacy: .public)")
            return
        }
        checkBoot()
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
        var details: Details = ["macos": .string(ProcessInfo.processInfo.operatingSystemVersionString),
                                "pid": .number(Double(getpid()))]
        if let model = RecorderProbes.model() { details["model"] = .string(model) }
        record(.recorderStart, "Recorder started (Mac Hub \(version))", details)

        primeState()
        powerWatcher.onEvent = { [weak self] in self?.handlePower($0) }
        powerWatcher.start()
        driveWatcher.onChange = { [weak self] in self?.handleDrive($0) }
        driveWatcher.start()
        // DiskArbitration first reports every disk already attached; those aren't news.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.drivesSettled() }

        watchWorkspace()
        watchPowerSource()
        watchThermal()
        watchHelper()
        watchNetwork()
        updateRunningApps()
        rememberVersions(of: NSWorkspace.shared.runningApplications)

        schedule(every: 60) { $0.heartbeat() }
        schedule(every: 15 * 60) { $0.snapshotAssertions(reason: "every 15 minutes", force: false) }
        schedule(every: 5 * 60) { $0.collectLogs() }
        schedule(every: 5 * 60) { $0.scanReportsAndInstalls() }
        schedule(every: 6 * 3600) { $0.archivePowerLogs() }
        heartbeat()
        snapshotAssertions(reason: "recorder started", force: true)
        trackHolds()
        scanReportsAndInstalls()
        collectLogs()
        archivePowerLogs()
        log.notice("Recorder started")
    }

    private func schedule(every seconds: TimeInterval, _ action: @escaping @MainActor (Recorder) -> Void) {
        let timer = Timer(timeInterval: seconds, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { if let self { action(self) } }
        }
        timer.tolerance = min(10, seconds / 10)
        RunLoop.main.add(timer, forMode: .common)
        timers.append(timer)
    }

    private func primeState() {
        lastLid = SystemProbe.lidClosed()
        lastCapabilities = RecorderProbes.systemCapabilities()
        lastPower = SystemProbe.powerSource()
        lastChargerWatts = RecorderProbes.chargerDetails()["charger_watts"].flatMap {
            if case .number(let w) = $0 { w } else { nil }
        }
        lastThermal = SystemProbe.thermal()
        lastHolding = HelperStateFile.read()?.holding
        let lastSleep = try? store?.lastEvent(kind: .sleep)
        lastSleepAt = lastSleep?.at
        lastWakeAt = try? store?.lastEvent(kind: .wake)?.at
        if lastSleep?.details["dark_wake"] != .bool(true) { driveSleepAt = lastSleepAt }
        driveWakeAt = lastWakeAt
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        screenLocked = (session?["CGSSessionScreenIsLocked"] as? Bool) ?? false
    }

    // MARK: Recording

    private func record(_ kind: EventKind, _ summary: String, _ details: Details = [:], at: Date = Date()) {
        guard let store else { return }
        do {
            try store.record(RecordedEvent(at: at, boot: boot, kind: kind, summary: summary, details: details))
        } catch {
            log.error("Couldn't record \(kind.rawValue, privacy: .public): \(String(describing: error), privacy: .public)")
        }
        if !kind.isChatty { onChange?() }
    }

    /// For other parts of the app, such as alerts, to add to the record.
    func note(_ kind: EventKind, _ summary: String, _ details: Details = [:]) {
        record(kind, summary, details)
    }

    private func setMeta(_ key: String, _ value: String?) {
        try? store?.setMeta(key, value)
    }

    private func setMetaList(_ key: String, _ list: [String]) {
        let data = (try? JSONEncoder().encode(list)) ?? Data()
        setMeta(key, String(data: data, encoding: .utf8))
    }

    private func metaList(_ key: String) -> [String] {
        guard let text = store?.meta(key), let data = text.data(using: .utf8) else { return [] }
        return (try? JSONDecoder().decode([String].self, from: data)) ?? []
    }

    // MARK: Boot and the previous shutdown

    private func checkBoot() {
        guard let store, let boot else { return }
        let previousBoot = store.meta("boot").flatMap(Int64.init)
        if previousBoot == boot {
            previousShutdown = (try? store.lastEvent(kind: .boot))?.details["headline"]?.string
            return
        }
        let firstRun = previousBoot == nil
        let bootDate = Date(timeIntervalSince1970: TimeInterval(boot))
        let lastBeat = try? store.lastHeartbeat(before: bootDate)
        let powerOff = (try? store.lastEvent(kind: .powerOff, before: bootDate))
            .flatMap { $0.boot == previousBoot ? $0.at : nil }

        let reportsSince = store.meta("reports_checked_at").flatMap(Double.init).map(Date.init(timeIntervalSince1970:))
            ?? bootDate.addingTimeInterval(-7 * 86400)
        let reports = LogSources.reports(newerThan: reportsSince)
        let installsSince = store.meta("installs_checked_at").flatMap(Double.init).map(Date.init(timeIntervalSince1970:))
            ?? .distantPast
        let installs = LogSources.installs(newerThan: installsSince)
        let windowStart = (lastBeat?.at ?? bootDate.addingTimeInterval(-3600)).addingTimeInterval(-600)
        let windowEnd = bootDate.addingTimeInterval(1800)

        let beforeBoot = reports.filter { $0.date <= bootDate.addingTimeInterval(600) }
        let facts = PreviousBootFacts(
            bootTime: bootDate,
            shutdownReason: RecorderProbes.shutdownReason(),
            lastHeartbeat: lastBeat?.at,
            powerOffAt: powerOff,
            lastSleepAt: try? store.lastEvent(kind: .sleep, before: bootDate)?.at,
            lastWakeAt: try? store.lastEvent(kind: .wake, before: bootDate)?.at,
            panicReports: beforeBoot.filter(\.isPanic).map(\.name),
            stallReports: beforeBoot.filter(\.isShutdownStall).filter { $0.date >= windowStart }.map(\.name),
            installsBetween: installs.filter { $0.date >= windowStart && $0.date <= windowEnd }.map(\.label),
            runningApps: metaList("running_apps"),
            mountedDrives: metaList("mounted_drives"))
        let verdict = ShutdownAnalysis.verdict(for: facts, firstRun: firstRun)
        var details: Details = ["cause": .string(verdict.cause.rawValue), "headline": .string(verdict.headline)]
        if let reason = facts.shutdownReason { details["shutdown_reason"] = .string(reason) }
        if let beat = facts.lastHeartbeat { details["last_heartbeat"] = .number(beat.timeIntervalSince1970) }
        if let off = powerOff { details["power_off_at"] = .number(off.timeIntervalSince1970) }
        if !facts.runningApps.isEmpty { details["apps"] = .list(facts.runningApps) }
        if !facts.mountedDrives.isEmpty { details["drives"] = .list(facts.mountedDrives) }
        record(.boot, verdict.summary, details, at: bootDate)
        previousShutdown = verdict.headline

        recordInstalls(installs)
        recordReports(reports)
        let now = String(Date().timeIntervalSince1970)
        setMeta("boot", String(boot))
        setMeta("reports_checked_at", now)
        setMeta("installs_checked_at", now)
    }

    private func recordInstalls(_ installs: [LogSources.Install]) {
        for install in installs {
            var d: Details = ["name": .string(install.name)]
            if let v = install.version { d["version"] = .string(v) }
            if let p = install.process { d["installer"] = .string(p) }
            record(.install, "Installed \(install.label)", d, at: install.date)
        }
    }

    private func recordReports(_ reports: [LogSources.Report]) {
        for report in reports {
            LogSources.keepCopy(of: report, in: Self.reportsFolder)
            record(.report, "New report: \(report.name)",
                   ["file": .string(report.name), "folder": .string(report.url.deletingLastPathComponent().path)],
                   at: report.date)
        }
    }

    /// Crash reports and installs that appeared since the last look, every few minutes
    /// (the boot check only covers the time before this boot).
    private func scanReportsAndInstalls() {
        guard store != nil else { return }
        let startedAt = Date()
        func since(_ key: String) -> Date {
            store?.meta(key).flatMap(Double.init).map(Date.init(timeIntervalSince1970:)) ?? startedAt.addingTimeInterval(-3600)
        }
        recordReports(LogSources.reports(newerThan: since("reports_checked_at")))
        recordInstalls(LogSources.installs(newerThan: since("installs_checked_at")))
        setMeta("reports_checked_at", String(startedAt.timeIntervalSince1970))
        setMeta("installs_checked_at", String(startedAt.timeIntervalSince1970))
    }

    // MARK: Sleep, wake, lid and dark wake

    private func handlePower(_ event: SystemPowerWatcher.Event) {
        switch event {
        case .willSleep:
            lastSleepAt = Date()
            var details = RecorderProbes.wakeDetails()
            sleepCycleAtSleep = details["sleep_wake_uuid"]?.string
            let power = SystemProbe.powerSource().rawValue
            let lid = SystemProbe.lidClosed()
            let heldOff = !SystemProbe.pidsHoldingPreventSystemSleep().isEmpty
            sleepWasDarkWake = SleepWords.isDarkWake(power: power, sleepHeldOff: heldOff)
            if !sleepWasDarkWake { driveSleepAt = lastSleepAt }
            details["power"] = .string(power)
            if let lid { details["lid_closed"] = .bool(lid) }
            details["dark_wake"] = .bool(sleepWasDarkWake)
            record(.sleep, SleepWords.goingToSleep(lidClosed: lid, power: power, sleepHeldOff: heldOff), details)
            snapshotAssertions(reason: "going to sleep", force: true)
        case .willPowerOn:
            break
        case .hasPoweredOn:
            let now = Date()
            let sleptFor = lastSleepAt.map { now.timeIntervalSince($0) }
            lastWakeAt = now
            if !sleepWasDarkWake { driveWakeAt = now }
            let details = RecorderProbes.wakeDetails()
            let caps = RecorderProbes.systemCapabilities()
            lastCapabilities = caps
            let why = details["wake_reason"]?.string ?? details["wake_type"]?.string ?? "reason unknown"
            let cycle = details["sleep_wake_uuid"]?.string
            let sameCycle = cycle != nil && cycle == sleepCycleAtSleep
            record(.wake, SleepWords.woke(capability: RecorderProbes.capabilityName(caps), reason: why,
                                          afterSleeping: sleptFor, sameCycle: sameCycle,
                                          fromDarkWake: sleepWasDarkWake), details)
            sleepWasDarkWake = false
            snapshotAssertions(reason: "woke", force: true)
            checkRootDomain()
            heartbeat()
            // powerd writes its wake lines a moment later.
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in self?.collectLogs() }
        case .rootDomainMessage:
            checkRootDomain()
        }
    }

    private func checkRootDomain() {
        let lid = SystemProbe.lidClosed()
        if let lid, lid != lastLid {
            lastLid = lid
            record(.lid, lid ? "Lid closed" : "Lid opened",
                   ["power": .string(SystemProbe.powerSource().rawValue)])
        }
        let caps = RecorderProbes.systemCapabilities()
        if let caps, caps != lastCapabilities {
            let before = lastCapabilities
            lastCapabilities = caps
            // Sleep and wake are recorded on their own (a dark wake as a "sleep"), and macOS
            // flips these a while after them; this catches dark <-> full wake while awake.
            guard caps != 0, let before, before != 0 else { return }
            if let sleep = lastSleepAt, lastWakeAt.map({ $0 < sleep }) ?? true { return }
            let to = RecorderProbes.capabilityName(caps)
            let text = to == "dark wake"
                ? "Full wake → dark wake (screen off, background only)"
                : "Dark wake → full wake"
            var details = RecorderProbes.wakeDetails()
            details["from"] = .number(Double(before))
            record(.capability, text, details)
        }
    }

    // MARK: Power source, charger, thermal and the helper

    private func watchPowerSource() {
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard let source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let recorder = Unmanaged<Recorder>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { recorder.powerSourceChanged() }
        }, context)?.takeRetainedValue() else { return }
        powerSourceLoop = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }

    private func powerSourceChanged() {
        let reading = RecorderProbes.power()
        let charger = RecorderProbes.chargerDetails()
        let watts: Double? = if case .number(let w) = charger["charger_watts"] { w } else { nil }
        var details = charger
        if let c = reading.charge { details["charge"] = .number(Double(c)) }
        if let lid = SystemProbe.lidClosed() { details["lid_closed"] = .bool(lid) }

        if reading.source != lastPower {
            lastPower = reading.source
            lastChargerWatts = watts
            let charge = reading.charge.map { " at \($0)%" } ?? ""
            switch reading.source {
            case .ac:
                let name = charger["charger_name"]?.string.map { ", \($0)" } ?? ""
                record(.power, "Charger plugged in (\(watts.map { "\(Int($0)) W" } ?? "? W")\(name))\(charge)", details)
            case .battery:
                record(.power, "On battery\(charge)", details)
                // Unplugged during a lid-closed dark wake: macOS drops the hold and really
                // sleeps, without telling apps it's going to sleep again.
                if sleepWasDarkWake, SystemProbe.lidClosed() == true {
                    sleepWasDarkWake = false
                    lastSleepAt = Date()
                    driveSleepAt = lastSleepAt
                    let wake = RecorderProbes.wakeDetails()
                    sleepCycleAtSleep = wake["sleep_wake_uuid"]?.string
                    record(.sleep, SleepWords.unpluggedInDarkWake,
                           wake.merging(["power": .string("battery"), "lid_closed": .bool(true), "dark_wake": .bool(false)]) { $1 })
                }
            case .unknown:
                record(.power, "Power source unknown", details)
            }
        } else if reading.source == .ac, let watts, watts != lastChargerWatts {
            lastChargerWatts = watts
            record(.power, "Charger now offers \(Int(watts)) W", details)
        }
    }

    private func watchThermal() {
        observers.append(NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { [weak self] in self?.thermalChanged() }
        })
    }

    private func thermalChanged() {
        let level = SystemProbe.thermal()
        guard level != lastThermal else { return }
        lastThermal = level
        var details: Details = ["state": .string(level.rawValue)]
        if let t = RecorderProbes.batteryTemperature() { details["battery_temp_c"] = .number(t) }
        record(.thermal, "Thermal state: \(level.rawValue)", details)
    }

    private func watchHelper() {
        notify_register_dispatch(MacHubIDs.helperStateChangedNotification, &helperToken, .main) { _ in
            MainActor.assumeIsolated { (NSApp.delegate as? AppDelegate)?.recorder.helperChanged() }
        }
    }

    fileprivate func helperChanged() {
        guard let state = HelperStateFile.read(), state.holding != lastHolding else { return }
        lastHolding = state.holding
        var details: Details = ["power": .string(state.power.rawValue), "thermal": .string(state.thermal.rawValue)]
        if let lid = state.lidClosed { details["lid_closed"] = .bool(lid) }
        if let reason = state.releaseReason { details["reason"] = .string(reason.rawValue) }
        record(.keepAwake, state.holding ? "Keep-awake: holding the Mac awake"
               : "Keep-awake: let go (\(state.releaseReason?.rawValue ?? "no reason"))", details)
    }

    // MARK: Workspace: display, lock, power off, apps

    private func watchWorkspace() {
        let center = NSWorkspace.shared.notificationCenter
        func on(_ name: Notification.Name, _ action: @escaping @MainActor (Recorder, AppInfo?) -> Void) {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let app = AppInfo(note)
                MainActor.assumeIsolated { if let self { action(self, app) } }
            })
        }
        on(NSWorkspace.screensDidSleepNotification) { r, _ in r.record(.display, "Display off") }
        on(NSWorkspace.screensDidWakeNotification) { r, _ in r.record(.display, "Display on") }
        on(NSWorkspace.willPowerOffNotification) { r, _ in r.willPowerOff() }
        on(NSWorkspace.didLaunchApplicationNotification) { r, app in r.appChanged(app, launched: true) }
        on(NSWorkspace.didTerminateApplicationNotification) { r, app in r.appChanged(app, launched: false) }

        let distributed = DistributedNotificationCenter.default()
        for (name, text, locked) in [("com.apple.screenIsLocked", "Screen locked", true),
                                     ("com.apple.screenIsUnlocked", "Screen unlocked", false)] {
            observers.append(distributed.addObserver(forName: .init(name), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.screenLocked = locked
                    self?.record(.screenLock, text)
                }
            })
        }
    }

    private func willPowerOff() {
        powerOffAt = Date()
        let apps = runningAppNames()
        let drives = tracker.mountedExternalNames
        setMetaList("running_apps", apps)
        setMetaList("mounted_drives", drives)
        record(.powerOff, "macOS is restarting, shutting down or logging out",
               ["apps": .list(apps), "drives": .list(drives)])
    }

    private func runningAppNames() -> [String] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap(\.localizedName)
            .sorted()
    }

    private func updateRunningApps() {
        setMetaList("running_apps", runningAppNames())
    }

    /// The parts of an app notification the recorder keeps.
    struct AppInfo: Sendable {
        let name: String
        let bundleID: String?
        let pid: Int32
        let isRegular: Bool

        init?(_ note: Notification) {
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return nil
            }
            pid = app.processIdentifier
            bundleID = app.bundleIdentifier
            name = app.localizedName ?? app.bundleIdentifier ?? "pid \(app.processIdentifier)"
            isRegular = app.activationPolicy == .regular
            version = Self.version(at: app.bundleURL)
        }

        let version: String?

        /// Read from disk each time: `Bundle` caches, and an updater swaps the app underneath it.
        static func version(at bundle: URL?) -> String? {
            guard let bundle,
                  let data = try? Data(contentsOf: bundle.appending(path: "Contents/Info.plist")),
                  let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
            else { return nil }
            let short = info["CFBundleShortVersionString"] as? String
            let build = info["CFBundleVersion"] as? String
            return short.map { short in build.map { $0 == short ? short : "\(short) (\($0))" } ?? short } ?? build
        }
    }

    private func appChanged(_ app: AppInfo?, launched: Bool) {
        guard let app, app.isRegular else { return }
        let name = app.name
        var details: Details = ["pid": .number(Double(app.pid))]
        if let id = app.bundleID { details["bundle_id"] = .string(id) }
        if let version = app.version { details["version"] = .string(version) }
        record(launched ? .appLaunch : .appQuit, "\(launched ? "Opened" : "Quit") \(name)", details)
        updateRunningApps()
        guard let id = app.bundleID else { return }
        if !launched {
            lastQuit[id] = Date()
            return
        }
        var versions = appVersions()
        let old = versions[id]
        let quitAgo = lastQuit[id].map { Date().timeIntervalSince($0) }
        if let summary = AppUpdates.summary(name: name, from: old, to: app.version, quitAgo: quitAgo) {
            var d: Details = ["bundle_id": .string(id), "from": .string(old ?? ""), "to": .string(app.version ?? "")]
            if let quitAgo { d["quit_seconds_before"] = .number(quitAgo.rounded()) }
            record(.appUpdate, summary, d)
        }
        if let version = app.version, version != old {
            versions[id] = version
            setAppVersions(versions)
        }
    }

    private func appVersions() -> [String: String] {
        guard let text = store?.meta("app_versions"), let data = text.data(using: .utf8) else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    private func setAppVersions(_ versions: [String: String]) {
        let data = (try? JSONEncoder().encode(versions)) ?? Data()
        setMeta("app_versions", String(data: data, encoding: .utf8))
    }

    /// Notes the versions of apps already running, so their next update is noticed too.
    private func rememberVersions(of apps: [NSRunningApplication]) {
        var versions = appVersions()
        var changed = false
        for app in apps where app.activationPolicy == .regular {
            guard let id = app.bundleIdentifier, let version = AppInfo.version(at: app.bundleURL) else { continue }
            if let old = versions[id], old != version {
                // Updated while Mac Hub wasn't watching.
                record(.appUpdate, AppUpdates.summary(name: app.localizedName ?? id, from: old, to: version, quitAgo: nil)!,
                       ["bundle_id": .string(id), "from": .string(old), "to": .string(version)])
            }
            if versions[id] != version { versions[id] = version; changed = true }
        }
        if changed { setAppVersions(versions) }
    }

    // MARK: Drives

    private func handleDrive(_ change: DriveTracker.Change) {
        let context = DriveTracker.Context(now: Date(), lastSleepAt: driveSleepAt, lastWakeAt: driveWakeAt,
                                           powerOffAt: powerOffAt, screenLocked: screenLocked)
        let output = tracker.apply(change, context: context)
        guard drivesReady else { return }
        if let output { record(.drive, output.summary, output.details) }
        setMetaList("mounted_drives", tracker.mountedExternalNames)
    }

    private func drivesSettled() {
        drivesReady = true
        let attached = tracker.mountedExternalNames
        setMetaList("mounted_drives", attached)
        let watched = attached.filter { tracker.watchedNames.contains($0.lowercased()) }
        let names = attached.map { watched.contains($0) ? "\($0) (watched)" : $0 }
        record(.drive, attached.isEmpty ? "No external drives mounted at start"
               : "Mounted at start: \(names.joined(separator: ", "))",
               ["drives": .list(attached), "watched": .list(watched)])
    }

    // MARK: Network

    private func watchNetwork() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { path in
            let kinds: [(NWInterface.InterfaceType, String)] = [(.wifi, "Wi-Fi"), (.wiredEthernet, "Ethernet"),
                                                                 (.cellular, "cellular"), (.other, "other")]
            let using = kinds.filter { path.usesInterfaceType($0.0) }.map(\.1)
            let status = switch path.status {
            case .satisfied: "online"
            case .unsatisfied: "offline"
            case .requiresConnection: "waiting for a connection"
            @unknown default: "unknown"
            }
            let text = using.isEmpty ? "Network: \(status)" : "Network: \(status) over \(using.joined(separator: ", "))"
            let expensive = path.isExpensive
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let recorder = (NSApp.delegate as? AppDelegate)?.recorder,
                          text != recorder.lastNetwork else { return }
                    recorder.lastNetwork = text
                    recorder.record(.network, text, ["status": .string(status), "interfaces": .list(using),
                                                     "expensive": .bool(expensive)])
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "machub.network"))
        pathMonitor = monitor
    }

    // MARK: Heartbeat

    private func heartbeat() {
        guard let store else { return }
        trackHolds()
        let now = Date()
        let reading = RecorderProbes.power()
        let lid = SystemProbe.lidClosed()
        let caps = RecorderProbes.systemCapabilities()
        let beat = Heartbeat(at: now, boot: boot, power: reading.source.rawValue, charge: reading.charge,
                             charging: reading.charging, batteryTempC: RecorderProbes.batteryTemperature(),
                             thermal: SystemProbe.thermal().rawValue, lidClosed: lid, capabilities: caps,
                             holding: HelperStateFile.read()?.holding)

        // A long silence with no sleep in between means a hang, in Mac Hub or the Mac.
        if let last = lastBeatAt, now.timeIntervalSince(last) > 180,
           (lastSleepAt.map { $0 < last } ?? true) {
            record(.gap, "No heartbeat for \(Int(now.timeIntervalSince(last) / 60)) min with no sleep recorded",
                   ["from": .number(last.timeIntervalSince1970)])
        }
        lastBeatAt = now
        do { try store.record(beat) } catch {
            log.error("Couldn't record a heartbeat: \(String(describing: error), privacy: .public)")
        }

        // Backstop: macOS should always sleep on battery with the lid closed.
        if lid == true, reading.source == .battery, (caps ?? 0) != 0 {
            let since = batteryLidSince ?? now
            batteryLidSince = since
            if !warnedBatteryLid, now.timeIntervalSince(since) >= 60 {
                warnedBatteryLid = true
                record(.warning, "Awake on battery with the lid closed for over a minute",
                       ["since": .number(since.timeIntervalSince1970), "capabilities": .number(Double(caps ?? 0))])
            }
        } else {
            batteryLidSince = nil
            warnedBatteryLid = false
        }

        let today = Self.localDay(now)
        if store.meta("battery_health_day") != today {
            setMeta("battery_health_day", today)
            let health = RecorderProbes.batteryHealth()
            let cycles = health["CycleCount"]?.string ?? "?"
            let max = health["AppleRawMaxCapacity"]?.string ?? "?"
            let design = health["DesignCapacity"]?.string ?? "?"
            record(.battery, "Battery: \(cycles) cycles, holds \(max) of \(design) mAh", health)
        }
    }

    /// yyyy-MM-dd in the Mac's time zone.
    static func localDay(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    // MARK: Assertions

    /// Who's keeping the Mac awake, compared each minute. A long job run under `caffeinate`
    /// leaves the time it stopped, which is the clue when something kills it.
    private func trackHolds() {
        let holders = Set(RecorderProbes.assertionHolders()
            .filter { AwakeHolder.isWatched(process: $0.process, type: $0.type) }
            .map { AwakeHolder(pid: $0.pid, process: $0.process) })
        for change in holds.update(holders, now: Date()) {
            var details: Details = [:]
            switch change {
            case .started(let h):
                details = ["process": .string(h.process), "pid": .number(Double(h.pid))]
            case .stopped(let h, let held, let known):
                details = ["process": .string(h.process), "pid": .number(Double(h.pid)),
                           "held_seconds": .number(held.rounded()), "start_known": .bool(known)]
            }
            record(.hold, HoldTracker.summary(change), details)
        }
    }

    private func snapshotAssertions(reason: String, force: Bool) {
        let holders = RecorderProbes.assertionHolders()
        let lines = holders.map(\.line)
        guard force || lines != lastHolders else { return }
        lastHolders = lines
        let processes = Array(Set(holders.map(\.process))).sorted()
        record(.assertions, "\(holders.count) power assertions (\(reason)): \(processes.joined(separator: ", "))",
               ["holders": .list(lines), "reason": .string(reason)])
    }

    // MARK: Unified log and powerd's files

    private func collectLogs() {
        guard let store, !collectingLogs else { return }
        collectingLogs = true
        let since = store.meta("log_cursor").flatMap(Double.init).map(Date.init(timeIntervalSince1970:))
            ?? Date().addingTimeInterval(-3 * 86400)
        Task.detached(priority: .utility) {
            let result = Result { try LogSources.unifiedLog(since: since) }
            await MainActor.run { [weak self] in self?.logsCollected(result) }
        }
    }

    private func logsCollected(_ result: Result<[LogLine], Error>) {
        collectingLogs = false
        switch result {
        case .success(let lines):
            guard let store, let newest = lines.map(\.at).max() else { return }
            do {
                try store.record(lines)
                setMeta("log_cursor", String(newest.timeIntervalSince1970))
            } catch {
                log.error("Couldn't store log lines: \(String(describing: error), privacy: .public)")
            }
        case .failure(let error):
            log.error("Couldn't read the unified log: \(String(describing: error), privacy: .public)")
        }
    }

    private func archivePowerLogs() {
        guard !archiving else { return }
        archiving = true
        let folder = Self.powerLogsFolder
        Task.detached(priority: .background) {
            let result = Result { try LogSources.archivePowerLogs(into: folder) }
            await MainActor.run { [weak self] in
                self?.archiving = false
                if case .failure(let error) = result {
                    self?.log.error("Couldn't copy powerd's logs: \(String(describing: error), privacy: .public)")
                }
            }
        }
    }

    // MARK: For the menu

    func recentEvents(limit: Int = 15) -> [RecordedEvent] {
        guard let store else { return [] }
        let events = (try? store.events(from: Date().addingTimeInterval(-7 * 86400), newestFirst: true)) ?? []
        return Array(events.filter { !$0.kind.isChatty }.prefix(limit))
    }

    func recent(_ kind: EventKind, limit: Int) -> [RecordedEvent] {
        (try? store?.events(from: .distantPast, kinds: [kind], limit: limit, newestFirst: true)) ?? []
    }

    /// When a volume was mounted, if it is now, and when the recorder last saw it.
    func driveSeen(_ name: String) -> (mountedSince: Date?, lastSeen: Date?) {
        let lastSeen = try? store?.lastDriveEvent(named: name)
        guard tracker.mountedExternalNames.contains(name) else { return (nil, lastSeen) }
        // Mounted since before Mac Hub started has no "mounted" event: call it long ago.
        let mounted = (try? store?.lastDriveEvent(named: name, change: "mounted")) ?? .distantPast
        return (mounted, lastSeen)
    }

    var recordingSince: Date? { store?.firstStartDate }
    var sizeOnDisk: Int64 {
        let extra = [Self.reportsFolder, Self.powerLogsFolder].reduce(Int64(0)) { total, folder in
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
            return total + files.reduce(Int64(0)) {
                $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }
        }
        return (store?.sizeOnDisk ?? 0) + extra
    }

    /// The last `hours` as plain text for a Claude conversation.
    func timeline(hours: Double = 24) -> String {
        guard let store else { return "Mac Hub's recorder isn't running: \(startError ?? "unknown error")" }
        return Self.timeline(store: store, hours: hours)
    }

    /// Also used by `MacHub --timeline [hours]`, which prints it and exits.
    nonisolated static func timeline(store: RecorderStore, hours: Double) -> String {
        let end = Date()
        let start = end.addingTimeInterval(-hours * 3600)
        var header = ["\(RecorderProbes.model() ?? "Mac"), \(ProcessInfo.processInfo.operatingSystemVersionString)"]
        if let boot = RecorderProbes.bootTime() {
            let previous = (try? store.lastEvent(kind: .boot))?.details["headline"]?.string
            header.append("Booted \(Date(timeIntervalSince1970: TimeInterval(boot)).formatted(date: .abbreviated, time: .standard))"
                          + (previous.map { "; previous shutdown: \($0)" } ?? ""))
        }
        return Timeline.render(
            events: (try? store.events(from: start, to: end)) ?? [],
            logLines: (try? store.logLines(from: start, to: end)) ?? [],
            heartbeats: (try? store.heartbeats(from: start, to: end)) ?? [],
            from: start, to: end, header: header)
    }
}
