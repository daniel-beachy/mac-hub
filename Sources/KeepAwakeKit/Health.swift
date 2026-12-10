import Foundation

/// The menu app's verdict on the keep-awake helper.
public enum HelperHealth: Equatable, Sendable {
    /// Running, heartbeat fresh, and macOS agrees with what it says.
    case healthy(holding: Bool)
    /// No state file, or its process is gone.
    case notRunning
    /// The process exists but hasn't written its heartbeat for a while.
    case notResponding
    /// It says it holds the Mac awake, but macOS lists no such hold from it.
    case holdMissing
    /// What it holds doesn't match the rules for the conditions it reports.
    case holdMismatch

    public var isHealthy: Bool {
        if case .healthy = self { return true }
        return false
    }
}

public enum HelperHealthCheck {
    /// The helper writes every 30 seconds; allow for a missed beat or two.
    public static let staleAfter: TimeInterval = 120

    /// - Parameters:
    ///   - lastWake: when the Mac last woke (or the app started). A sleeping helper
    ///     can't write, so staleness only counts once both are older than `staleAfter`.
    ///   - processAlive: the state file's pid is a running `MacHubAwake`.
    ///   - systemSeesHold: macOS lists a `PreventSystemSleep` assertion from that pid.
    public static func evaluate(state: HelperState?, now: Date, lastWake: Date?,
                                processAlive: Bool, systemSeesHold: Bool) -> HelperHealth {
        guard let state, processAlive else { return .notRunning }
        let sinceBeat = now.timeIntervalSince(state.updatedAt)
        let sinceWake = lastWake.map { now.timeIntervalSince($0) } ?? .infinity
        if sinceBeat > staleAfter && sinceWake > staleAfter { return .notResponding }
        if state.holding && !systemSeesHold { return .holdMissing }
        let expected = KeepAwakePolicy.decide(enabled: state.enabled, power: state.power, thermal: state.thermal)
        if (expected == .hold) != state.holding { return .holdMismatch }
        return .healthy(holding: state.holding)
    }
}
