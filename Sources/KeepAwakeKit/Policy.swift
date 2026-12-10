import Foundation

public enum PowerSource: String, Codable, Sendable {
    case ac, battery, unknown
}

public enum ThermalLevel: String, Codable, Sendable {
    case nominal, fair, serious, critical

    public init(_ state: ProcessInfo.ThermalState) {
        switch state {
        case .nominal: self = .nominal
        case .fair: self = .fair
        case .serious: self = .serious
        case .critical: self = .critical
        @unknown default: self = .critical
        }
    }

    public var isTooHot: Bool { self == .serious || self == .critical }
}

public enum KeepAwakeDecision: Equatable, Sendable {
    case hold
    case release(Reason)

    public enum Reason: String, Codable, Sendable {
        case switchedOff = "switched off"
        case onBattery = "on battery"
        case tooHot = "too hot"
        case unknownPower = "power source unknown"
    }
}

/// When to hold the `PreventSystemSleep` assertion.
///
/// The lid test (docs/PLAN.md) showed that this one assertion, held on the charger,
/// turns a lid close into a dark wake with the screen off, and that macOS itself
/// ignores it on battery. The lid is deliberately not an input: holding it with the
/// lid open on the charger changes nothing, and holding it before the lid closes means
/// there is no race at the moment of closing.
public enum KeepAwakePolicy {
    public static func decide(enabled: Bool, power: PowerSource, thermal: ThermalLevel) -> KeepAwakeDecision {
        guard enabled else { return .release(.switchedOff) }
        switch power {
        case .battery: return .release(.onBattery)
        case .unknown: return .release(.unknownPower)
        case .ac: break
        }
        if thermal.isTooHot { return .release(.tooHot) }
        return .hold
    }
}
