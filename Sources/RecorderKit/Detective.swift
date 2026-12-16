import Foundation

/// A process keeping the Mac awake, such as `caffeinate` wrapped around a long job.
public struct AwakeHolder: Hashable, Sendable {
    public let pid: Int32
    public let process: String

    public init(pid: Int32, process: String) {
        self.pid = pid
        self.process = process
    }

    /// macOS's own processes that hold off sleep for a moment around sleep and wake,
    /// such as WindowServer's grace period when a display comes back.
    static let systemProcesses: Set<String> = ["WindowServer", "powerd", "kernel_task", "loginwindow"]

    /// Worth following: anything holding a full `PreventSystemSleep`, and `caffeinate` of any kind.
    /// Mac Hub's own helper has its own events, and macOS's brief holds aren't worth a line.
    public static func isWatched(process: String, type: String) -> Bool {
        process != "MacHubAwake" && !systemProcesses.contains(process)
            && (type == "PreventSystemSleep" || process == "caffeinate")
    }
}

/// Notices holders starting and stopping between checks, so a long job that died
/// (with its `caffeinate`) leaves a time stamp.
public struct HoldTracker: Sendable {
    public enum Change: Equatable, Sendable {
        case started(AwakeHolder)
        /// `heldFor` is at least this long; `knownStart` says whether it started while Mac Hub watched.
        case stopped(AwakeHolder, heldFor: TimeInterval, knownStart: Bool)
    }

    private var since: [AwakeHolder: (date: Date, known: Bool)] = [:]
    private var primed = false

    public init() {}

    public mutating func update(_ holders: Set<AwakeHolder>, now: Date) -> [Change] {
        defer { primed = true }
        var changes: [Change] = []
        for holder in holders.sorted(by: { ($0.process, $0.pid) < ($1.process, $1.pid) }) where since[holder] == nil {
            since[holder] = (now, primed)
            if primed { changes.append(.started(holder)) }
        }
        for (holder, start) in since.sorted(by: { ($0.key.process, $0.key.pid) < ($1.key.process, $1.key.pid) })
        where !holders.contains(holder) {
            since[holder] = nil
            changes.append(.stopped(holder, heldFor: now.timeIntervalSince(start.date), knownStart: start.known))
        }
        return changes
    }

    public static func summary(_ change: Change) -> String {
        switch change {
        case .started(let h):
            return "\(h.process) (pid \(h.pid)) started keeping the Mac awake"
        case .stopped(let h, let held, let known):
            return "\(h.process) (pid \(h.pid)) stopped keeping the Mac awake, after \(known ? "" : "at least ")\(duration(held))"
        }
    }

    public static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60)
        if minutes < 1 { return "under a minute" }
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60, rest = minutes % 60
        return rest == 0 ? "\(hours) h" : "\(hours) h \(rest) min"
    }
}

/// App updates seen as a change of version between launches, such as an app's own
/// updater quitting it, swapping it out and relaunching it.
public enum AppUpdates {
    /// How soon after quitting a relaunch counts as "relaunched for the update".
    public static let relaunchWindow: TimeInterval = 120

    public static func summary(name: String, from old: String?, to new: String?, quitAgo: TimeInterval?) -> String? {
        guard let old, let new, old != new else { return nil }
        var text = "\(name) updated from \(old) to \(new)"
        if let quitAgo, quitAgo >= 0, quitAgo <= relaunchWindow {
            text += ", relaunching \(Int(quitAgo.rounded())) s after it quit (anything running inside it was stopped)"
        }
        return text
    }
}

/// Words for sleep and wake events that say why the Mac went to sleep and whether it
/// really slept. Two cases read wrongly with plain words:
/// - A sleep cut short (the lid opened again within a second or two) still sends macOS's
///   "going to sleep" and "woke" messages, and the wake reason left over from the
///   previous wake.
/// - On power with something holding off sleep (Mac Hub's keep-awake, `caffeinate -s`),
///   closing the lid or choosing Sleep sends the same messages, but macOS goes into a dark
///   wake: programs, the network and drives keep running; the display, sound and Bluetooth
///   audio stop.
public enum SleepWords {
    /// A wake this soon after starting to sleep, in the same sleep cycle, means the
    /// sleep was cut short.
    public static let cutShortWithin: TimeInterval = 10

    /// `power` is the power source's raw value: "ac", "battery" or "unknown".
    /// `sleepHeldOff` is true when something holds off system sleep (a
    /// `PreventSystemSleep` assertion), which macOS only honors on power.
    public static func goingToSleep(lidClosed: Bool?, power: String, sleepHeldOff: Bool = false) -> String {
        if isDarkWake(power: power, sleepHeldOff: sleepHeldOff) {
            return lidClosed == true
                ? "Lid closed: dark wake (still running; display, sound and Bluetooth audio off)"
                : "Sleep held off: dark wake instead (still running; display, sound and Bluetooth audio off)"
        }
        switch (lidClosed, power) {
        case (true, "battery"):
            return "Going to sleep: lid closed on battery (keep-awake only works on power)"
        case (true, _):
            return "Going to sleep: lid closed"
        case (_, "battery"):
            return "Going to sleep on battery"
        default:
            return "Going to sleep"
        }
    }

    /// Unplugging during a lid-closed dark wake: macOS ignores the hold on battery and
    /// sleeps, but sends apps no second "going to sleep" message.
    public static let unpluggedInDarkWake = "Unplugged with the lid closed: going to sleep (keep-awake only works on power)"

    /// Whether a "going to sleep" message is really the start of a dark wake: on power,
    /// with something holding off sleep, whether the lid closed or Sleep was chosen.
    public static func isDarkWake(power: String, sleepHeldOff: Bool) -> Bool {
        power == "ac" && sleepHeldOff
    }

    /// `sameCycle` is true when macOS's sleep cycle ID didn't change between the sleep
    /// and this wake: the Mac never got as far as sleeping, so the wake reason is old.
    /// `fromDarkWake` is true when the "sleep" before was a dark wake.
    public static func woke(capability: String, reason: String, afterSleeping seconds: TimeInterval?,
                            sameCycle: Bool, fromDarkWake: Bool = false) -> String {
        if fromDarkWake {
            let after = seconds.map { " after \(span($0)) in dark wake" } ?? " from dark wake"
            return "Back to a \(capability)\(after)"
        }
        if let seconds, seconds >= 0, seconds <= cutShortWithin, sameCycle {
            return "Didn't actually sleep: back in a \(capability) \(span(seconds)) after it started"
        }
        return "Woke into a \(capability): \(reason)"
    }

    static func span(_ seconds: TimeInterval) -> String {
        if seconds < 1 { return "under a second" }
        if seconds < 60 { return "\(Int(seconds.rounded())) s" }
        return HoldTracker.duration(seconds)
    }
}
