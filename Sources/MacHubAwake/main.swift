// Mac Hub's keep-awake helper.
//
// One job: while the switch is on and the Mac is on the charger (and not too hot),
// hold a `PreventSystemSleep` power assertion, so a closed lid gives a dark wake with
// the screen off instead of sleep. macOS ignores that assertion on battery, and the
// helper lets go of it there too.
//
// launchd starts it at login and restarts it if it ever exits (KeepAlive). It has no
// UI, no database and no dependency beyond KeepAwakeKit, so nothing in the menu app
// can break it. It writes its state to awake-state.json for the menu app to read and
// logs each change to the unified log (subsystem io.github.daniel-beachy.machub,
// category awake).

import Foundation
import IOKit
import IOKit.ps
import IOKit.pwr_mgt
import KeepAwakeKit
import notify
import os

@MainActor
final class KeepAwake {
    private let log = Logger(subsystem: MacHubIDs.logSubsystem, category: "awake")
    private let version = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "dev"
    private let startedAt = Date()
    private var assertionID: IOPMAssertionID = 0
    private var holding = false
    private var current: HelperState?
    private var notifyPort: IONotificationPortRef?
    private var rootDomainNotifier: io_object_t = 0
    private var settingsToken: Int32 = 0
    private var heartbeat: Timer?
    private var sources: [DispatchSourceSignal] = []

    func start() {
        log.notice("Keep-awake helper \(self.version, privacy: .public) starting (pid \(getpid()))")
        watchPowerSource()
        watchRootDomain()
        watchThermalState()
        watchSettings()
        watchTermination()
        heartbeat = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in
            MainActor.assumeIsolated { keepAwake.evaluate(trigger: "heartbeat") }
        }
        evaluate(trigger: "start")
    }

    // MARK: Deciding

    func evaluate(trigger: String) {
        let enabled = Settings.keepAwakeEnabled
        let power = SystemProbe.powerSource()
        let thermal = SystemProbe.thermal()
        let lid = SystemProbe.lidClosed()
        let decision = KeepAwakePolicy.decide(enabled: enabled, power: power, thermal: thermal)

        switch decision {
        case .hold: acquire()
        case .release: release()
        }

        let reason: KeepAwakeDecision.Reason? = {
            if case .release(let r) = decision { return r }
            return nil
        }()
        let now = Date()
        let changed = current.map {
            $0.enabled != enabled || $0.power != power || $0.thermal != thermal
                || $0.lidClosed != lid || $0.holding != holding
        } ?? true

        let state = HelperState(
            version: version, pid: getpid(), startedAt: startedAt, updatedAt: now,
            enabled: enabled, power: power, lidClosed: lid, thermal: thermal,
            holding: holding, releaseReason: reason,
            lastChangeAt: changed ? now : (current?.lastChangeAt ?? now))
        current = state

        if changed {
            let lidText = lid.map { $0 ? "closed" : "open" } ?? "unknown"
            log.notice("""
                \(trigger, privacy: .public): switch \(enabled ? "on" : "off", privacy: .public), \
                power \(power.rawValue, privacy: .public), lid \(lidText, privacy: .public), \
                thermal \(thermal.rawValue, privacy: .public) -> \
                \(self.holding ? "holding" : "not holding (\(reason?.rawValue ?? "?"))", privacy: .public)
                """)
        }
        do {
            try HelperStateFile.write(state)
        } catch {
            log.error("Couldn't write state file: \(error.localizedDescription, privacy: .public)")
        }
        if changed { notify_post(MacHubIDs.helperStateChangedNotification) }
    }

    private func acquire() {
        guard !holding else { return }
        let result = IOPMAssertionCreateWithName(
            "PreventSystemSleep" as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "Mac Hub: stay awake with the lid closed on power" as CFString,
            &assertionID)
        if result == kIOReturnSuccess {
            holding = true
        } else {
            log.error("IOPMAssertionCreateWithName failed: \(result)")
        }
    }

    private func release() {
        guard holding else { return }
        IOPMAssertionRelease(assertionID)
        assertionID = 0
        holding = false
    }

    // MARK: Watching

    private func watchPowerSource() {
        let source = IOPSNotificationCreateRunLoopSource({ _ in
            MainActor.assumeIsolated { keepAwake.evaluate(trigger: "power source changed") }
        }, nil)?.takeRetainedValue()
        if let source {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
        } else {
            log.error("Couldn't watch the power source; relying on the heartbeat")
        }
    }

    /// Lid changes arrive as general-interest messages on IOPMrootDomain. Rather than
    /// decode each message, re-read the lid state and re-evaluate on any of them.
    private func watchRootDomain() {
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else {
            log.error("Couldn't create an IOKit notification port; relying on the heartbeat")
            return
        }
        notifyPort = port
        CFRunLoopAddSource(CFRunLoopGetMain(),
                           IONotificationPortGetRunLoopSource(port).takeUnretainedValue(), .defaultMode)
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return }
        defer { IOObjectRelease(root) }
        let result = IOServiceAddInterestNotification(port, root, kIOGeneralInterest, { _, _, _, _ in
            MainActor.assumeIsolated { keepAwake.evaluate(trigger: "lid or power event") }
        }, nil, &rootDomainNotifier)
        if result != kIOReturnSuccess {
            log.error("Couldn't watch the lid: \(result)")
        }
    }

    private func watchThermalState() {
        NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { keepAwake.evaluate(trigger: "thermal state changed") }
        }
    }

    private func watchSettings() {
        notify_register_dispatch(MacHubIDs.settingsChangedNotification, &settingsToken, .main) { _ in
            MainActor.assumeIsolated { keepAwake.evaluate(trigger: "switch changed") }
        }
    }

    private func watchTermination() {
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler {
                MainActor.assumeIsolated { keepAwake.stop(signal: sig) }
            }
            source.resume()
            sources.append(source)
        }
    }

    private func stop(signal: Int32) {
        release()
        log.notice("Keep-awake helper stopping on signal \(signal)")
        exit(0)
    }
}

let keepAwake = KeepAwake()
keepAwake.start()
CFRunLoopRun()
