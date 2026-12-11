import Foundation

/// What Mac Hub knows at startup about how the previous boot ended.
public struct PreviousBootFacts: Sendable, Equatable {
    public var bootTime: Date                 // this boot
    public var shutdownReason: String?        // kern.shutdownreason, as macOS gives it
    public var lastHeartbeat: Date?           // the recorder's last sign of life before this boot
    public var powerOffAt: Date?              // macOS announced a restart or shutdown (after the last boot)
    public var lastSleepAt: Date?             // the last sleep before this boot
    public var lastWakeAt: Date?              // the last wake before this boot
    public var panicReports: [String]         // new panic reports
    public var stallReports: [String]         // new shutdown-stall reports
    public var installsBetween: [String]      // installs dated between the last heartbeat and this boot
    public var runningApps: [String]          // apps open when the previous boot ended, as far as Mac Hub knows
    public var mountedDrives: [String]        // external volumes mounted when it ended

    public init(bootTime: Date, shutdownReason: String? = nil, lastHeartbeat: Date? = nil,
                powerOffAt: Date? = nil, lastSleepAt: Date? = nil, lastWakeAt: Date? = nil,
                panicReports: [String] = [], stallReports: [String] = [], installsBetween: [String] = [],
                runningApps: [String] = [], mountedDrives: [String] = []) {
        self.bootTime = bootTime
        self.shutdownReason = shutdownReason
        self.lastHeartbeat = lastHeartbeat
        self.powerOffAt = powerOffAt
        self.lastSleepAt = lastSleepAt
        self.lastWakeAt = lastWakeAt
        self.panicReports = panicReports
        self.stallReports = stallReports
        self.installsBetween = installsBetween
        self.runningApps = runningApps
        self.mountedDrives = mountedDrives
    }
}

public struct ShutdownVerdict: Sendable, Equatable {
    public enum Cause: String, Sendable {
        case normal            // macOS restarted or shut down when asked
        case update            // a restart that came with an install
        case panic             // a kernel panic
        case watchdog          // the Mac hung and the watchdog reset it
        case unexpected        // no warning at all: power loss, a forced power-off or a hang
        case unknown           // no earlier record to compare with (first run)
    }

    public var cause: Cause
    public var headline: String      // short, for the menu
    public var summary: String       // one line with everything known
}

public enum ShutdownAnalysis {
    /// Turns the facts into one verdict. Prefers saying what is known over guessing.
    public static func verdict(for f: PreviousBootFacts, firstRun: Bool) -> ShutdownVerdict {
        if firstRun {
            return ShutdownVerdict(cause: .unknown, headline: "First start of the recorder",
                                   summary: "First start of the recorder; nothing earlier to compare with."
                                       + (f.shutdownReason.map { " macOS's shutdown reason: \($0)." } ?? ""))
        }
        let watchdog = f.shutdownReason?.lowercased().contains("wdog") == true
        let announced = f.powerOffAt != nil

        var cause: ShutdownVerdict.Cause
        var headline: String
        if !f.panicReports.isEmpty {
            cause = .panic
            headline = "kernel panic"
        } else if announced {
            cause = f.installsBetween.isEmpty ? .normal : .update
            headline = f.installsBetween.isEmpty ? "restart or shut down from macOS" : "restart for an update"
            if !f.stallReports.isEmpty { headline += ", which got stuck" }
            if watchdog { headline += " and was finished by a watchdog reset" }
        } else if watchdog {
            cause = .watchdog
            headline = "the Mac hung and the watchdog reset it"
        } else {
            cause = .unexpected
            headline = "unexpected: power loss, a forced power-off or a hang"
        }

        var parts = ["Previous shutdown: \(headline)."]
        if let last = f.lastHeartbeat {
            parts.append("Last sign of life \(format(last)), \(gap(from: last, to: f.bootTime)) before this boot.")
            if let sleep = f.lastSleepAt, sleep > last.addingTimeInterval(-90),
               f.lastWakeAt.map({ $0 < sleep }) ?? true {
                parts.append("It was asleep at the time.")
            }
        }
        if let reason = f.shutdownReason, !reason.isEmpty { parts.append("macOS's reason: \(reason).") }
        if !f.panicReports.isEmpty { parts.append("Panic report: \(f.panicReports.joined(separator: ", ")).") }
        if !f.stallReports.isEmpty { parts.append("Shutdown-stall report: \(f.stallReports.joined(separator: ", ")).") }
        if !f.installsBetween.isEmpty { parts.append("Installed: \(f.installsBetween.joined(separator: ", ")).") }
        parts.append(f.runningApps.isEmpty ? "No apps recorded as open."
                     : "Open: \(f.runningApps.joined(separator: ", ")).")
        parts.append(f.mountedDrives.isEmpty ? "No external drives attached."
                     : "Drives attached: \(f.mountedDrives.joined(separator: ", ")).")
        return ShutdownVerdict(cause: cause, headline: headline, summary: parts.joined(separator: " "))
    }

    static func gap(from start: Date, to end: Date) -> String {
        let seconds = max(0, Int(end.timeIntervalSince(start)))
        if seconds < 120 { return "\(seconds) s" }
        if seconds < 7200 { return "\(seconds / 60) min" }
        if seconds < 172_800 { return "\(seconds / 3600) h \(seconds % 3600 / 60) min" }
        return "\(seconds / 86400) days"
    }

    static func format(_ date: Date) -> String {
        date.formatted(.dateTime.month(.abbreviated).day().hour().minute().second())
    }
}
