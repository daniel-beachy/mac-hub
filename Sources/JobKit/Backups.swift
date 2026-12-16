import Foundation

/// A backup folder's copies, read as they are: no backup script has to change.
public enum BackupFolder: Equatable, Sendable {
    case missing
    case unreadable(String)
    /// `newest` and `previous` by modification date; `count` of copies (files, not folders).
    case copies(newest: BackupCopy?, previous: BackupCopy?, count: Int)
}

public struct BackupCopy: Equatable, Sendable {
    public var name: String
    public var modified: Date
    public var size: Int64

    public init(name: String, modified: Date, size: Int64) {
        self.name = name; self.modified = modified; self.size = size
    }
}

/// What Time Machine's own settings file says (`/Library/Preferences/com.apple.TimeMachine.plist`,
/// no admin needed, but macOS requires Full Disk Access), plus when Mac Hub's recorder last saw its drive.
public struct TimeMachineFacts: Equatable, Sendable {
    public var setUp: Bool
    public var problem: String?
    public var autoBackup = true
    public var lastBackup: Date?
    public var lastAttempt: Date?
    /// macOS's result code for the last attempt; 0 means it worked.
    public var lastResult: Int?
    public var driveName: String?
    /// When its drive was mounted, if it is now.
    public var driveMountedSince: Date?
    /// When its drive was last seen by the recorder (mounted or going away).
    public var driveLastSeen: Date?

    public static let needsFullDiskAccess =
        "Mac Hub needs Full Disk Access to read it (System Settings > Privacy & Security > Full Disk Access)"

    public init(setUp: Bool = true, problem: String? = nil) {
        self.setUp = setUp; self.problem = problem
    }

    /// Reads the settings file's dictionary. The newest finished backup is the newest of
    /// `SnapshotDates`; the destination is the one `LastDestinationID` names, else the first.
    public static func parse(_ plist: [String: Any]) -> TimeMachineFacts {
        let destinations = plist["Destinations"] as? [[String: Any]] ?? []
        guard !destinations.isEmpty else { return TimeMachineFacts(setUp: false) }
        let lastID = plist["LastDestinationID"] as? String
        let destination = destinations.first { $0["DestinationID"] as? String == lastID } ?? destinations[0]
        var facts = TimeMachineFacts()
        facts.autoBackup = (plist["AutoBackup"] as? NSNumber)?.boolValue ?? true
        facts.lastBackup = (destination["SnapshotDates"] as? [Date])?.max()
        facts.lastAttempt = (destination["AttemptDates"] as? [Date])?.max()
        facts.lastResult = (destination["RESULT"] as? NSNumber)?.intValue
        facts.driveName = destination["LastKnownVolumeName"] as? String
        return facts
    }
}

extension JobHealth {
    /// A backup still counts as on time this long after its drive was plugged in.
    public static let driveGrace: TimeInterval = 2 * 3600

    static func backup(_ folder: String, _ within: TimeInterval, _ snap: JobSnapshot, _ calendar: Calendar) -> CheckResult {
        var result = CheckResult()
        let expanded = (folder as NSString).expandingTildeInPath
        let short = (expanded as NSString).abbreviatingWithTildeInPath
        switch snap.backupFolders[expanded] ?? .missing {
        case .missing:
            result.problems.append("\(short) is missing.")
            result.backupSummary = "folder missing"
        case .unreadable(let why):
            result.unchecked = true
            result.notes.append("Can't read \(short): \(why).")
        case .copies(let newest, let previous, let count):
            result.link = URL(fileURLWithPath: expanded)
            guard let newest else {
                result.problems.append("There are no copies in \(short).")
                result.backupSummary = "no copies yet"
                return result
            }
            result.backupSummary = "\(ago(newest.modified, snap.now)), \(bytes(newest.size)), \(count == 1 ? "1 copy" : "\(count) copies")"
            if snap.now.timeIntervalSince(newest.modified) > within {
                if snap.now.timeIntervalSince(snap.awakeSince) < wakeGrace {
                    result.unchecked = true
                    result.notes.append("Checking again once the Mac has been awake a while.")
                } else {
                    result.problems.append("Its newest copy is from \(format(newest.modified, snap.now, calendar)), more than \(describe(age: within)) ago.")
                }
            }
            // A copy that suddenly shrinks usually ran but copied too little.
            if let previous, previous.size > 0, newest.size * 2 < previous.size {
                result.problems.append("Its newest copy (\(newest.name), \(bytes(newest.size))) is under half the size of the one before (\(bytes(previous.size))).")
            }
        }
        return result
    }

    static func timeMachine(_ backupWithin: TimeInterval, _ driveWithin: TimeInterval,
                            _ snap: JobSnapshot, _ calendar: Calendar) -> CheckResult {
        var result = CheckResult()
        guard let tm = snap.timeMachine else {
            result.unchecked = true
            result.notes.append("Time Machine wasn't read this time.")
            return result
        }
        if let problem = tm.problem {
            result.unchecked = true
            result.notes.append("Can't read Time Machine's settings: \(problem).")
            result.backupSummary = problem == TimeMachineFacts.needsFullDiskAccess
                ? "not checked: Mac Hub needs Full Disk Access" : "not checked: can't read its settings"
            return result
        }
        guard tm.setUp else {
            result.problems.append("Time Machine has no backup drive set up.")
            result.backupSummary = "not set up"
            return result
        }
        let drive = tm.driveName ?? "its drive"
        let last = tm.lastBackup.map { format($0, snap.now, calendar) } ?? "never"
        result.backupSummary = "last backup \(tm.lastBackup.map { ago($0, snap.now) } ?? "never")"
            + (tm.driveMountedSince != nil ? ", \(drive) connected" : "")

        if !tm.autoBackup {
            result.problems.append("Automatic backups are off (System Settings > General > Time Machine).")
        }
        if let code = tm.lastResult, code != 0, let attempt = tm.lastAttempt, attempt > (tm.lastBackup ?? .distantPast) {
            result.problems.append("Its last attempt (\(format(attempt, snap.now, calendar))) failed (code \(code)).")
        }

        // The drive counts as seen at its last backup too, from before the recorder's history.
        let seen = [tm.driveMountedSince != nil ? snap.now : nil, tm.driveLastSeen, tm.lastBackup].compactMap { $0 }.max()
        let backupAge = tm.lastBackup.map { snap.now.timeIntervalSince($0) } ?? .infinity
        if let seen, snap.now.timeIntervalSince(seen) > driveWithin {
            result.problems.append("\(drive) hasn't been connected since \(format(seen, snap.now, calendar)), so there's been no backup since \(last).")
        } else if seen == nil {
            result.problems.append("No backup yet, and \(drive) hasn't been seen.")
        } else if backupAge > backupWithin, let seen, snap.now.timeIntervalSince(seen) < backupWithin {
            // The drive was here lately but no backup finished. Give a fresh plug-in time to run.
            let pluggedLately = tm.driveMountedSince.map { snap.now.timeIntervalSince($0) < driveGrace } ?? false
            if pluggedLately || snap.now.timeIntervalSince(snap.awakeSince) < wakeGrace {
                result.unchecked = true
                result.notes.append("\(drive) was just connected; checking again once Time Machine has had time to run.")
            } else {
                result.problems.append("No finished backup since \(last), though \(drive) was connected.")
            }
        }
        return result
    }

    static func ago(_ date: Date, _ now: Date) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        if seconds < 3600 { return "\(max(1, Int(seconds / 60))) min ago" }
        if seconds < 2 * 86400 { return "\(Int(seconds / 3600)) h ago" }
        return "\(Int(seconds / 86400)) days ago"
    }

    static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }
}
