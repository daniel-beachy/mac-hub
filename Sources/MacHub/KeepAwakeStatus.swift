import Foundation
import KeepAwakeKit
import ServiceManagement

/// Everything the menu shows about keep-awake, gathered in one pass.
struct KeepAwakeStatus {
    enum Icon { case awake, sleeps, problem }

    var switchOn: Bool
    var power: PowerSource
    var lidClosed: Bool?
    var state: HelperState?
    var health: HelperHealth
    var helperService: SMAppService.Status
    var helperRegistrationError: String?

    @MainActor
    static func gather(lastWake: Date, helperRegistrationError: String?) -> KeepAwakeStatus {
        let state = HelperStateFile.read()
        let alive = state.map { SystemProbe.processName(pid: $0.pid) == MacHubIDs.helperExecutableName } ?? false
        let seesHold = state.map { SystemProbe.pidsHoldingPreventSystemSleep().contains($0.pid) } ?? false
        let health = HelperHealthCheck.evaluate(state: state, now: Date(), lastWake: lastWake,
                                                processAlive: alive, systemSeesHold: seesHold)
        return KeepAwakeStatus(
            switchOn: Settings.keepAwakeEnabled,
            power: SystemProbe.powerSource(),
            lidClosed: SystemProbe.lidClosed(),
            state: state,
            health: health,
            helperService: SMAppService.agent(plistName: MacHubIDs.helperPlistName).status,
            helperRegistrationError: helperRegistrationError)
    }

    var helperOK: Bool { health.isHealthy && helperService == .enabled }

    var icon: Icon {
        guard helperOK else { return .problem }
        if case .healthy(holding: true) = health { return .awake }
        return .sleeps
    }

    /// One line: what a closed lid would do right now.
    var summary: String {
        if !switchOn { return "Off: a closed lid sleeps normally" }
        if let reason = state?.releaseReason, helperOK {
            switch reason {
            case .switchedOff: return "Off: a closed lid sleeps normally"
            case .onBattery: return "On battery: a closed lid sleeps normally"
            case .tooHot: return "The Mac is hot: letting it sleep"
            case .unknownPower: return "Power source unknown: letting it sleep"
            }
        }
        if case .healthy(holding: true) = health { return "On power: a closed lid stays awake, screen off" }
        switch power {
        case .battery: return "On battery: a closed lid sleeps normally"
        default: return "A closed lid may sleep: the helper isn't holding it awake"
        }
    }

    var conditions: String {
        let lid = lidClosed.map { $0 ? "Lid closed" : "Lid open" } ?? "Lid unknown"
        let power: String = switch self.power {
        case .ac: "on power"
        case .battery: "on battery"
        case .unknown: "power unknown"
        }
        return "\(lid), \(power)"
    }

    /// The helper's health, in words.
    var helperLine: String {
        switch helperService {
        case .requiresApproval: return "Keep-awake helper needs approval in Login Items"
        case .notRegistered, .notFound:
            if let helperRegistrationError { return "Keep-awake helper not set up: \(helperRegistrationError)" }
            return "Keep-awake helper not set up"
        case .enabled: break
        @unknown default: break
        }
        switch health {
        case .healthy(holding: true): return "Keep-awake helper: running, holding the Mac awake"
        case .healthy(holding: false): return "Keep-awake helper: running, standing by"
        case .notRunning: return "Keep-awake helper: not running"
        case .notResponding: return "Keep-awake helper: not responding"
        case .holdMissing: return "Keep-awake helper: running, but macOS shows no hold"
        case .holdMismatch: return "Keep-awake helper: running, but not following the rules"
        }
    }

    var helperDetail: String? {
        guard let state else { return nil }
        let time = DateFormatter.localizedString(from: state.startedAt, dateStyle: .none, timeStyle: .short)
        return "Helper \(state.version), pid \(state.pid), running since \(time)"
    }
}
