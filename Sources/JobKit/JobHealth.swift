import Foundation

/// What launchd says about a job.
public struct LaunchdJob: Equatable, Sendable {
    public var pid: Int?
    /// A wait status: the exit code is in the high byte, a signal in the low bits.
    public var lastExitStatus: Int?
    public var logPath: String?

    public init(pid: Int? = nil, lastExitStatus: Int? = nil, logPath: String? = nil) {
        self.pid = pid; self.lastExitStatus = lastExitStatus; self.logPath = logPath
    }
}

/// A file a `fresh` check looks at.
public enum FileAge: Equatable, Sendable {
    case missing
    case unreadable(String)
    case modified(Date)
}

/// A status file a job writes into Mac Hub's `status/` folder.
public struct JobStatusReport: Equatable, Sendable, Codable {
    public enum Outcome: String, Sendable, Codable { case ok, failed, skipped }
    public var state: Outcome
    public var summary: String?
    public var finished: Date

    public init(state: Outcome, summary: String? = nil, finished: Date) {
        self.state = state; self.summary = summary; self.finished = finished
    }

    public static func parse(_ data: Data) throws -> JobStatusReport {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            guard let date = ClaudeFiles.date(text) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                        debugDescription: "\"\(text)\" isn't an ISO 8601 time"))
            }
            return date
        }
        return try decoder.decode(JobStatusReport.self, from: data)
    }
}

public enum StatusFile: Equatable, Sendable {
    case missing
    case unreadable(String)
    case report(JobStatusReport)
}

/// Everything the watcher gathered in one pass. Built by the app, judged by `JobHealth`.
public struct JobSnapshot: Sendable {
    public var now: Date
    /// When the Mac last woke, or Mac Hub started, whichever is later.
    public var awakeSince: Date
    /// Loaded launchd jobs, by label. A label that isn't here isn't loaded.
    public var launchd: [String: LaunchdJob] = [:]
    /// Launch agent and daemon plists found on disk, label to path.
    public var installed: [String: String] = [:]
    /// The Claude app's scheduled tasks, or nil if they couldn't be read.
    public var claudeTasks: [ClaudeTask]?
    public var claudeProblem: String?
    /// The newest run of each task, by task ID.
    public var claudeRuns: [String: ClaudeRun] = [:]
    public var claudeAppRunning = true
    /// By expanded path.
    public var files: [String: FileAge] = [:]
    /// By status name.
    public var statuses: [String: StatusFile] = [:]
    /// By expanded path.
    public var backupFolders: [String: BackupFolder] = [:]
    /// Only read when a row has a `timemachine` check.
    public var timeMachine: TimeMachineFacts?

    public init(now: Date, awakeSince: Date) {
        self.now = now
        self.awakeSince = awakeSince
    }
}

public enum JobState: String, Sendable, Codable {
    case ok
    case bad
    case paused
    /// Not judged this time: no checks, unreadable data, or the Mac only just woke.
    case unchecked
}

public struct JobVerdict: Equatable, Sendable {
    /// Stable across checks: the row's name, or "unlisted …" for jobs missing from the list.
    public var key: String
    public var name: String
    public var state: JobState
    public var problems: [String] = []
    public var notes: [String] = []
    /// What a click opens: the run in Claude, or the job's log.
    public var link: URL?
    public var unlisted = false
    /// For backups: one line for the menu's Backups list, such as "2 h ago, 2.4 MB, 32 copies".
    public var backupSummary: String?
}

public enum JobHealth {
    /// How long after a scheduled time a run still counts as on time.
    public static let runGrace: TimeInterval = 3 * 3600
    /// How long a run may go without finishing before it counts as stuck.
    public static let stuckAfter: TimeInterval = 2 * 3600
    /// After a wake, time-based checks wait this long, so jobs can catch up first.
    public static let wakeGrace: TimeInterval = 30 * 60

    public static func evaluate(_ list: JobList, _ snap: JobSnapshot, calendar: Calendar = .current) -> [JobVerdict] {
        var verdicts = list.jobs.map { judge($0, snap, calendar) }
        verdicts += unlisted(list, snap)
        return verdicts
    }

    // MARK: Listed jobs

    static func judge(_ job: ListedJob, _ snap: JobSnapshot, _ calendar: Calendar) -> JobVerdict {
        var verdict = JobVerdict(key: job.name, name: job.name, state: .ok)
        verdict.problems = job.problems
        var anyUnchecked = job.checks.isEmpty && job.problems.isEmpty
        var paused = false
        if job.checks.isEmpty && job.problems.isEmpty { verdict.notes.append("No Mac Hub check in the jobs list yet.") }

        for check in job.checks {
            let result: CheckResult
            switch check {
            case .launchd(let label, let always): result = launchd(label, always, snap)
            case .claude(let id): result = claude(id, snap, calendar)
            case .fresh(let path, let within): result = fresh(path, within, snap)
            case .status(let name, let within): result = status(name, within, snap)
            case .backup(let folder, let within): result = backup(folder, within, snap, calendar)
            case .timeMachine(let backupWithin, let driveWithin):
                result = timeMachine(backupWithin, driveWithin, snap, calendar)
            }
            if verdict.backupSummary == nil { verdict.backupSummary = result.backupSummary }
            verdict.problems += result.problems
            verdict.notes += result.notes
            if verdict.link == nil { verdict.link = result.link }
            if result.unchecked { anyUnchecked = true }
            if result.paused { paused = true }
        }
        if !verdict.problems.isEmpty { verdict.state = .bad }
        else if paused { verdict.state = .paused }
        else if anyUnchecked { verdict.state = .unchecked }
        return verdict
    }

    struct CheckResult {
        var problems: [String] = []
        var notes: [String] = []
        var link: URL?
        var unchecked = false
        var paused = false
        var backupSummary: String?
    }

    static func launchd(_ label: String, _ alwaysRunning: Bool, _ snap: JobSnapshot) -> CheckResult {
        var result = CheckResult()
        guard let job = snap.launchd[label] else {
            result.problems.append(snap.installed[label] == nil
                ? "Isn't installed any more (no launch agent called \(label))."
                : "Is installed but not loaded, so it never runs (\(label)).")
            return result
        }
        if let log = job.logPath, !log.isEmpty, log != "/dev/null" { result.link = URL(fileURLWithPath: log) }
        if alwaysRunning {
            // A running KeepAlive job's last exit belongs to an earlier copy.
            if job.pid == nil { result.problems.append("Isn't running (\(label)).") }
        } else if let status = job.lastExitStatus, status != 0 {
            result.problems.append("Its last run failed: \(describe(exitStatus: status)).")
        }
        return result
    }

    public static func describe(exitStatus status: Int) -> String {
        let signal = status & 0x7f
        return signal != 0 ? "stopped by signal \(signal)" : "exit code \(status >> 8)"
    }

    static func claude(_ id: String, _ snap: JobSnapshot, _ calendar: Calendar) -> CheckResult {
        var result = CheckResult()
        guard let tasks = snap.claudeTasks else {
            result.unchecked = true
            result.notes.append("Can't read the Claude app's scheduled tasks: \(snap.claudeProblem ?? "unknown problem").")
            return result
        }
        guard let task = tasks.first(where: { $0.id == id }) else {
            result.problems.append("Isn't a Claude scheduled task any more (\(id)).")
            return result
        }
        let run = snap.claudeRuns[id]
        result.link = run?.link
        guard task.enabled else {
            result.paused = true
            result.notes.append("Paused in the Claude app.")
            return result
        }

        // The run before this one may have ended badly; judge the newest run we know of.
        if let run, run.started >= (task.lastRunAt ?? run.started).addingTimeInterval(-15 * 60) {
            if run.endedInError {
                let when = format(run.started, snap.now, calendar)
                if let limit = run.usageLimit {
                    result.problems.append("Its last run (\(when)) hit your \(limit) and didn't finish; run it again after that.")
                } else if let error = run.error {
                    let clipped = error.count > 160 ? error.prefix(157) + "..." : Substring(error)
                    result.problems.append("Its last run (\(when)) stopped with an error: \(clipped)")
                } else {
                    result.problems.append("Its last run (\(when)) stopped with an error.")
                }
            } else if run.completedTurns == 0,
                      snap.now.timeIntervalSince(run.lastActivity ?? run.started) > stuckAfter {
                result.problems.append("Its last run (\(format(run.started, snap.now, calendar))) never finished; it may be waiting for permission.")
            }
        }

        // Did the latest slot that's past its grace get a run?
        var slot: Date?
        if let cron = task.cron {
            do { slot = try CronSchedule(cron).previous(atOrBefore: snap.now.addingTimeInterval(-runGrace), calendar: calendar) }
            catch {
                result.unchecked = true
                result.notes.append("Can't read its schedule \"\(cron)\": \(error).")
                return result
            }
        } else if let fireAt = task.fireAt, fireAt <= snap.now.addingTimeInterval(-runGrace) {
            slot = fireAt
        }
        guard let slot, slot > (task.createdAt ?? .distantPast) else { return result }
        let ran = (task.lastScheduledFor.map { $0 >= slot.addingTimeInterval(-60) } ?? false)
            || (task.lastRunAt.map { $0 >= slot.addingTimeInterval(-20 * 60) } ?? false)
        guard !ran else { return result }
        if snap.now.timeIntervalSince(snap.awakeSince) < wakeGrace {
            result.unchecked = true
            result.notes.append("Checking again once the Mac has been awake a while.")
            return result
        }
        let app = snap.claudeAppRunning ? "" : " The Claude app isn't running."
        result.problems.append("Missed its run at \(format(slot, snap.now, calendar)).\(app)")
        return result
    }

    static func fresh(_ path: String, _ within: TimeInterval, _ snap: JobSnapshot) -> CheckResult {
        var result = CheckResult()
        let expanded = (path as NSString).expandingTildeInPath
        let short = (expanded as NSString).abbreviatingWithTildeInPath
        switch snap.files[expanded] ?? .missing {
        case .missing:
            result.problems.append("\(short) is missing.")
        case .unreadable(let why):
            result.unchecked = true
            result.notes.append("Can't read \(short): \(why).")
        case .modified(let date):
            result.link = URL(fileURLWithPath: expanded)
            guard snap.now.timeIntervalSince(date) > within else { break }
            if snap.now.timeIntervalSince(snap.awakeSince) < wakeGrace {
                result.unchecked = true
                result.notes.append("Checking again once the Mac has been awake a while.")
            } else {
                result.problems.append("\(short) last changed \(format(date, snap.now, .current)), more than \(describe(age: within)) ago.")
            }
        }
        return result
    }

    static func status(_ name: String, _ within: TimeInterval?, _ snap: JobSnapshot) -> CheckResult {
        var result = CheckResult()
        switch snap.statuses[name] ?? .missing {
        case .missing:
            result.problems.append("Hasn't written its status file (status/\(name).json) yet.")
        case .unreadable(let why):
            result.problems.append("Its status file (status/\(name).json) can't be read: \(why).")
        case .report(let report):
            let summary = report.summary.map { ": \($0)" } ?? ""
            switch report.state {
            case .failed: result.problems.append("Its last run failed\(summary).")
            case .skipped: result.notes.append("Last run skipped\(summary).")
            case .ok: if let text = report.summary { result.notes.append(text) }
            }
            if let within, snap.now.timeIntervalSince(report.finished) > within {
                if snap.now.timeIntervalSince(snap.awakeSince) < wakeGrace {
                    result.unchecked = true
                } else {
                    result.problems.append("Hasn't reported since \(format(report.finished, snap.now, .current)).")
                }
            }
        }
        return result
    }

    // MARK: Jobs missing from the list

    static func unlisted(_ list: JobList, _ snap: JobSnapshot) -> [JobVerdict] {
        let known = list.listedIDs.union(list.notWatched)
        var verdicts: [JobVerdict] = []
        for (label, path) in snap.installed.sorted(by: { $0.key < $1.key }) where !known.contains(.launchd(label)) {
            var verdict = JobVerdict(key: "unlisted launchd \(label)", name: label, state: .bad, unlisted: true)
            verdict.problems.append("Runs on its own but isn't in the jobs list (\((path as NSString).abbreviatingWithTildeInPath)).")
            verdicts.append(verdict)
        }
        for task in snap.claudeTasks ?? [] where task.enabled && task.isRecurring && !known.contains(.claude(task.id)) {
            var verdict = JobVerdict(key: "unlisted claude \(task.id)", name: task.name, state: .bad, unlisted: true)
            verdict.problems.append("A repeating Claude scheduled task (\(task.id)) that isn't in the jobs list.")
            verdict.link = snap.claudeRuns[task.id]?.link
            verdicts.append(verdict)
        }
        return verdicts
    }

    // MARK: Wording

    static func format(_ date: Date, _ now: Date, _ calendar: Calendar) -> String {
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        style.timeZone = calendar.timeZone
        let time = date.formatted(style)
        if calendar.isDate(date, inSameDayAs: now) { return "\(time) today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) { return "\(time) yesterday" }
        var day = Date.FormatStyle().weekday(.abbreviated).month(.abbreviated).day()
        day.timeZone = calendar.timeZone
        return "\(time) on \(date.formatted(day))"
    }

    static func describe(age: TimeInterval) -> String {
        if age >= 86400, age.truncatingRemainder(dividingBy: 86400) == 0 {
            let days = Int(age / 86400); return days == 1 ? "a day" : "\(days) days"
        }
        if age >= 3600 { let hours = Int(age / 3600); return hours == 1 ? "an hour" : "\(hours) hours" }
        return "\(Int(age / 60)) minutes"
    }
}

extension JobHealth {
    /// Plain text for `MacHub --jobs`: problems first, one job per line.
    public static func report(_ verdicts: [JobVerdict], listProblems: [String]) -> String {
        let mark: [JobState: String] = [.bad: "NEEDS A LOOK", .paused: "paused", .unchecked: "not checked", .ok: "ok"]
        let order: [JobState: Int] = [.bad: 0, .paused: 1, .unchecked: 2, .ok: 3]
        var lines = listProblems.map { "List: \($0)" }
        let sorted = verdicts.enumerated().sorted {
            let a = order[$0.element.state]!, b = order[$1.element.state]!
            return a != b ? a < b : $0.offset < $1.offset
        }.map(\.element)
        for verdict in sorted {
            let name = verdict.unlisted ? "\(verdict.name) (not in the list)" : verdict.name
            lines.append("\(mark[verdict.state]!.padding(toLength: 13, withPad: " ", startingAt: 0)) \(name)")
            if verdict.problems.isEmpty, let summary = verdict.backupSummary { lines.append("              Backup: \(summary)") }
            for text in verdict.problems + verdict.notes { lines.append("              \(text)") }
        }
        let bad = verdicts.filter { $0.state == .bad }.count
        lines.append("")
        lines.append(bad == 0 ? "All \(verdicts.count) jobs fine." : "\(bad) of \(verdicts.count) jobs need a look.")
        return lines.joined(separator: "\n") + "\n"
    }
}
