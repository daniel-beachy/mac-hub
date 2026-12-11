import Foundation

/// What kind of thing happened. Stored as the raw value in `events.kind`.
public enum EventKind: String, Sendable, CaseIterable, Codable {
    case recorderStart = "recorder_start"   // Mac Hub's recorder started
    case boot                               // first start after a new boot, with the previous shutdown's cause
    case powerOff = "power_off"             // macOS said it's about to restart, shut down or log out
    case sleep                              // the Mac is going to sleep
    case wake                               // the Mac woke (dark or full)
    case capability                         // dark wake <-> full wake without a sleep in between
    case lid
    case display
    case screenLock = "screen_lock"
    case power                              // charger plugged or unplugged
    case keepAwake = "keep_awake"           // the helper took or let go of its hold
    case assertions                         // who is holding the Mac awake
    case thermal
    case battery                            // daily battery health
    case appLaunch = "app_launch"
    case appQuit = "app_quit"
    case drive
    case network
    case install                            // a macOS or app install from InstallHistory
    case report                             // a new crash, panic or shutdown-stall report
    case gap                                // no heartbeat for a while without a sleep
    case alert                              // a clickable alert a job dropped in the alerts folder
    case job                                // the job watcher: a job turned bad, recovered or left the list
    case hold                               // a process (such as caffeinate) started or stopped keeping the Mac awake
    case appUpdate = "app_update"           // an app came back with a new version, often relaunched by its own updater
    case warning                            // something worth a look, such as awake on battery with the lid closed

    /// Kinds that make the timeline and the menu's recent events noisy.
    public var isChatty: Bool {
        switch self {
        case .assertions, .appLaunch, .appQuit, .network, .install, .report: true
        default: false
        }
    }
}

/// A value in an event's details. Stored as JSON so `json_extract` works in queries.
public enum DetailValue: Sendable, Equatable, Codable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case list([String])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else { self = .list(try c.decode([String].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .bool(let v): try c.encode(v)
        case .list(let v): try c.encode(v)
        }
    }

    public var string: String? {
        switch self {
        case .string(let v): v
        case .number(let v): v == v.rounded() ? String(Int(v)) : String(v)
        case .bool(let v): v ? "yes" : "no"
        case .list(let v): v.joined(separator: ", ")
        }
    }
}

public typealias Details = [String: DetailValue]

public struct RecordedEvent: Sendable, Equatable {
    public var id: Int64?
    public var at: Date
    public var boot: Int64?
    public var kind: EventKind
    public var summary: String
    public var details: Details

    public init(id: Int64? = nil, at: Date = Date(), boot: Int64? = nil, kind: EventKind,
                summary: String, details: Details = [:]) {
        self.id = id
        self.at = at
        self.boot = boot
        self.kind = kind
        self.summary = summary
        self.details = details
    }
}

/// One row a minute: enough to draw power, charge and heat over time and to spot gaps.
public struct Heartbeat: Sendable, Equatable {
    public var at: Date
    public var boot: Int64?
    public var power: String?
    public var charge: Int?
    public var charging: Bool?
    public var batteryTempC: Double?
    public var thermal: String?
    public var lidClosed: Bool?
    public var capabilities: Int?
    public var holding: Bool?

    public init(at: Date = Date(), boot: Int64? = nil, power: String? = nil, charge: Int? = nil,
                charging: Bool? = nil, batteryTempC: Double? = nil, thermal: String? = nil,
                lidClosed: Bool? = nil, capabilities: Int? = nil, holding: Bool? = nil) {
        self.at = at
        self.boot = boot
        self.power = power
        self.charge = charge
        self.charging = charging
        self.batteryTempC = batteryTempC
        self.thermal = thermal
        self.lidClosed = lidClosed
        self.capabilities = capabilities
        self.holding = holding
    }
}

/// A line copied from the unified log (powerd's sleep and wake lines, Mac Hub's own lines).
public struct LogLine: Sendable, Equatable {
    public var at: Date
    public var process: String
    public var subsystem: String
    public var category: String
    public var message: String

    public init(at: Date, process: String, subsystem: String, category: String, message: String) {
        self.at = at
        self.process = process
        self.subsystem = subsystem
        self.category = category
        self.message = message
    }
}
