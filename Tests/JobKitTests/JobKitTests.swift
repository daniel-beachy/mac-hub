import Foundation
import Testing
@testable import JobKit

private let pacific: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
    return calendar
}()

/// A local Pacific time, "2026-12-10 08:00".
private func at(_ text: String) -> Date {
    let formatter = DateFormatter()
    formatter.calendar = pacific
    formatter.timeZone = pacific.timeZone
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd HH:mm"
    return formatter.date(from: text)!
}

private let sampleList = """
# Background jobs

Intro text with a `launchd com.example.ignored` span that isn't in any section.

## Running now

| Job | Kind | When | Mac Hub checks |
|---|---|---|---|
| Vault backup (`com.example.backup`, a script) | launchd | Daily | `launchd com.example.backup` `fresh "~/Library/Logs/My Backup.log" 2d` |
| **Helper** | launchd | Always | `launchd com.example.helper running` |
| Follow-up | Claude task | 8 AM | `claude follow-up` |
| Inbox pull | launchd | Hourly | `status inbox-pull 2h` |
| Something new | app | ? | |
| Typo job | launchd | ? | `lanchd com.example.typo` |

Paused: something, in prose.

## Not watched

- `launchd com.vendor.cleaner`: a vendor's helper.
- `claude old-experiment`

## Coming soon

| Job | Mac Hub checks |
|---|---|
| Future job | `launchd com.example.future` |
"""

@Suite struct JobListTests {
    @Test func readsTheWatchedRows() {
        let list = JobList.parse(sampleList)
        #expect(list.jobs.map(\.name) == ["Vault backup", "Helper", "Follow-up", "Inbox pull", "Something new", "Typo job"])
        #expect(list.jobs[0].checks == [.launchd(label: "com.example.backup", alwaysRunning: false),
                                        .fresh(path: "~/Library/Logs/My Backup.log", within: 2 * 86400)])
        #expect(list.jobs[1].checks == [.launchd(label: "com.example.helper", alwaysRunning: true)])
        #expect(list.jobs[2].checks == [.claude(taskID: "follow-up")])
        #expect(list.jobs[3].checks == [.status(name: "inbox-pull", within: 7200)])
        #expect(list.jobs[4].checks.isEmpty && list.jobs[4].problems.isEmpty)
        #expect(list.jobs[5].problems.count == 1)
        #expect(list.jobs[5].problems[0].contains("lanchd"))
        #expect(list.notWatched == [.launchd("com.vendor.cleaner"), .claude("old-experiment")])
        #expect(!list.listedIDs.contains(.launchd("com.example.future")))
        #expect(!list.listedIDs.contains(.launchd("com.example.ignored")))
        #expect(list.problems.isEmpty)
    }

    @Test func aTableWithoutTheColumnIsReported() {
        let list = JobList.parse("## Running now\n\n| Job | When |\n|---|---|\n| Backup | Daily |\n")
        #expect(list.jobs.map(\.name) == ["Backup"])
        #expect(list.problems.count == 1)
    }

    @Test func checksAreStrict() {
        #expect(throws: (any Error).self) { try JobList.parseCheck("launchd") }
        #expect(throws: (any Error).self) { try JobList.parseCheck("launchd a b") }
        #expect(throws: (any Error).self) { try JobList.parseCheck("fresh ~/x") }
        #expect(throws: (any Error).self) { try JobList.parseCheck("fresh ~/x soon") }
        #expect(throws: (any Error).self) { try JobList.parseCheck("status ../escape") }
        #expect(throws: (any Error).self) { try JobList.parseCheck("cron 0 8 * * *") }
        #expect(JobList.parseAge("30m") == 1800)
        #expect(JobList.parseAge("1w") == 604800)
        #expect(JobList.parseAge("0d") == nil)
        #expect(JobList.tokens(#"fresh "a b/c" 2d"#) == ["fresh", "a b/c", "2d"])
        #expect(JobList.tableCells(#"| a \| b | c |"#) == ["a | b", "c"])
    }
}

@Suite struct CronTests {
    @Test func daily() throws {
        let cron = try CronSchedule("0 8 * * *")
        #expect(cron.previous(atOrBefore: at("2026-12-10 07:59"), calendar: pacific) == at("2026-12-09 08:00"))
        #expect(cron.previous(atOrBefore: at("2026-12-10 08:00"), calendar: pacific) == at("2026-12-10 08:00"))
        #expect(cron.previous(atOrBefore: at("2026-12-10 23:00"), calendar: pacific) == at("2026-12-10 08:00"))
    }

    @Test func weeklyAndQuarterly() throws {
        // Dec 13, 2026 is a Sunday.
        #expect(try CronSchedule("30 7 * * 0").previous(atOrBefore: at("2026-12-12 12:00"), calendar: pacific) == at("2026-12-06 07:30"))
        #expect(try CronSchedule("30 7 * * 7").previous(atOrBefore: at("2026-12-13 08:00"), calendar: pacific) == at("2026-12-13 07:30"))
        #expect(try CronSchedule("0 9 2 1,4,7,10 *").previous(atOrBefore: at("2026-12-11 00:00"), calendar: pacific) == at("2026-10-02 09:00"))
    }

    @Test func listsRangesStepsAndNames() throws {
        #expect(try CronSchedule("*/15 * * * *").previous(atOrBefore: at("2026-12-10 10:44"), calendar: pacific) == at("2026-12-10 10:30"))
        #expect(try CronSchedule("0 9 * * MON-FRI").previous(atOrBefore: at("2026-12-13 12:00"), calendar: pacific) == at("2026-12-11 09:00"))
        #expect(try CronSchedule("0 12,18 * * *").previous(atOrBefore: at("2026-12-10 17:00"), calendar: pacific) == at("2026-12-10 12:00"))
        // Both day fields restricted: the 1st of the month OR a Monday.
        let either = try CronSchedule("0 0 1 * 1")
        #expect(either.previous(atOrBefore: at("2026-12-09 12:00"), calendar: pacific) == at("2026-12-07 00:00"))
        #expect(either.previous(atOrBefore: at("2026-12-02 12:00"), calendar: pacific) == at("2026-12-01 00:00"))
    }

    @Test func badExpressionsThrow() {
        for bad in ["", "0 8 * *", "60 8 * * *", "0 8 * * 8", "0 8 5-1 * *", "0 8 * * */0", "x 8 * * *"] {
            #expect(throws: (any Error).self) { try CronSchedule(bad) }
        }
    }
}

@Suite struct ClaudeFileTests {
    @Test func readsTasks() throws {
        let data = Data("""
        { "scheduledTasks": [
            { "id": "follow-up", "displayName": "Follow-up (8 AM)", "cronExpression": "0 8 * * *", "enabled": true,
              "lastRunAt": "2026-12-10T16:00:53.477Z", "lastScheduledFor": "2026-12-10T16:00:00.000Z", "createdAt": 1795164174355 },
            { "id": "trip", "fireAt": 1797438600000, "enabled": false },
            { "displayName": "no id" }
          ], "recordedSkips": {} }
        """.utf8)
        let tasks = try ClaudeFiles.parseTasks(data)
        #expect(tasks.count == 2)
        #expect(tasks[0].name == "Follow-up (8 AM)")
        #expect(tasks[0].isRecurring)
        #expect(tasks[0].lastScheduledFor == ISO8601DateFormatter().date(from: "2026-12-10T16:00:00Z"))
        #expect(tasks[0].createdAt == Date(timeIntervalSince1970: 1795164174.355))
        #expect(tasks[1].name == "trip" && !tasks[1].enabled && !tasks[1].isRecurring)
        #expect(throws: (any Error).self) { try ClaudeFiles.parseTasks(Data("[]".utf8)) }
        #expect(throws: (any Error).self) { try ClaudeFiles.parseTasks(Data("{\"tasks\": []}".utf8)) }
    }

    @Test func readsRuns() {
        let run = ClaudeFiles.parseRun(Data("""
        { "sessionId": "local_abc", "scheduledTaskId": "follow-up", "createdAt": 1796659231521,
          "lastActivityAt": 1796659237270, "lastTurnEdgeAt": 1796659237248, "completedTurns": 1 }
        """.utf8), sessionID: "fallback")
        #expect(run?.sessionID == "local_abc")
        #expect(run?.link?.absoluteString == "claude://claude.ai/epitaxy/local_abc")
        #expect(run?.endedInError == false)
        #expect(ClaudeFiles.parseRun(Data(#"{"sessionId": "x", "createdAt": 1}"#.utf8), sessionID: "x") == nil)

        var failed = ClaudeRun(sessionID: "s", taskID: "t", started: Date(timeIntervalSince1970: 0))
        failed.errorAt = Date(timeIntervalSince1970: 100)
        failed.lastTurnEnded = Date(timeIntervalSince1970: 100.001)
        #expect(failed.endedInError)
        failed.lastTurnEnded = Date(timeIntervalSince1970: 500)  // a later turn finished
        #expect(!failed.endedInError)

        let limited = ClaudeFiles.parseRun(Data("""
        { "sessionId": "s", "scheduledTaskId": "t", "createdAt": 1, "errorAt": 1796659237248,
          "error": "You've hit your 5-hour limit · resets 4:30am (America/Los_Angeles)" }
        """.utf8), sessionID: "s")
        #expect(limited?.usageLimit == "5-hour usage limit (resets 4:30am)")
        #expect(limited?.endedInError == true)
        failed.error = "You've hit your Fable limit · resets Nov 21 at 9am (America/Los_Angeles). Switch to another model"
        #expect(failed.usageLimit == "Fable usage limit (resets Nov 21 at 9am)")
        failed.error = "No message found with message.uuid of: 2a3a"
        #expect(failed.usageLimit == nil)
    }

    @Test func readsStatusFiles() throws {
        let report = try JobStatusReport.parse(Data(#"{"state": "skipped", "summary": "Drive not connected", "finished": "2026-12-10T10:00:00Z"}"#.utf8))
        #expect(report.state == .skipped)
        #expect(throws: (any Error).self) { try JobStatusReport.parse(Data(#"{"state": "great", "finished": "2026-12-10T10:00:00Z"}"#.utf8)) }
        #expect(throws: (any Error).self) { try JobStatusReport.parse(Data(#"{"state": "ok", "finished": "yesterday"}"#.utf8)) }
    }
}

@Suite struct HealthTests {
    let now = at("2026-12-10 15:00")

    func snapshot() -> JobSnapshot {
        var snap = JobSnapshot(now: now, awakeSince: at("2026-12-10 06:00"))
        snap.launchd = [
            "com.example.backup": LaunchdJob(lastExitStatus: 0, logPath: "/tmp/backup.log"),
            "com.example.helper": LaunchdJob(pid: 123, lastExitStatus: 15),
        ]
        snap.installed = ["com.example.backup": "/Users/x/Library/LaunchAgents/com.example.backup.plist"]
        snap.claudeTasks = [ClaudeTask(id: "follow-up", name: "Follow-up", cron: "0 8 * * *",
                                       lastRunAt: at("2026-12-10 08:00").addingTimeInterval(53),
                                       lastScheduledFor: at("2026-12-10 08:00"), createdAt: at("2026-11-01 00:00"))]
        snap.files[("~/Library/Logs/My Backup.log" as NSString).expandingTildeInPath] = .modified(at("2026-12-10 12:15"))
        snap.statuses["inbox-pull"] = .report(JobStatusReport(state: .ok, finished: at("2026-12-10 14:30")))
        return snap
    }

    func verdict(_ name: String, _ snap: JobSnapshot) -> JobVerdict {
        JobHealth.evaluate(JobList.parse(sampleList), snap, calendar: pacific).first { $0.name == name }!
    }

    @Test func allGood() {
        let verdicts = JobHealth.evaluate(JobList.parse(sampleList), snapshot(), calendar: pacific)
        let states = Dictionary(uniqueKeysWithValues: verdicts.map { ($0.name, $0.state) })
        #expect(states == ["Vault backup": .ok, "Helper": .ok, "Follow-up": .ok, "Inbox pull": .ok,
                           "Something new": .unchecked, "Typo job": .bad])
        #expect(verdict("Vault backup", snapshot()).link == URL(fileURLWithPath: "/tmp/backup.log"))
    }

    @Test func launchdProblems() {
        var snap = snapshot()
        snap.launchd["com.example.backup"]?.lastExitStatus = 768
        #expect(verdict("Vault backup", snap).problems == ["Its last run failed: exit code 3."])
        snap.launchd["com.example.backup"] = nil
        #expect(verdict("Vault backup", snap).problems[0].hasPrefix("Is installed but not loaded"))
        snap.installed = [:]
        #expect(verdict("Vault backup", snap).problems[0].hasPrefix("Isn't installed any more"))
        snap.launchd["com.example.helper"]?.pid = nil
        #expect(verdict("Helper", snap).state == .bad)
        #expect(JobHealth.describe(exitStatus: 9) == "stopped by signal 9")
    }

    @Test func claudeRunsOnTimeLateAndMissed() {
        var snap = snapshot()
        // Ran late (Mac was asleep at 8): still counts.
        snap.claudeTasks![0].lastScheduledFor = at("2026-12-10 08:00")
        snap.claudeTasks![0].lastRunAt = at("2026-12-10 10:40")
        #expect(verdict("Follow-up", snap).state == .ok)
        // Last ran yesterday: today's 8 AM was missed once 11 AM passes.
        snap.claudeTasks![0].lastScheduledFor = at("2026-12-09 08:00")
        snap.claudeTasks![0].lastRunAt = at("2026-12-09 08:01")
        let missed = verdict("Follow-up", snap)
        #expect(missed.state == .bad)
        #expect(missed.problems == ["Missed its run at 8:00\u{202F}AM today."] || missed.problems == ["Missed its run at 8:00 AM today."])
        snap.claudeAppRunning = false
        #expect(verdict("Follow-up", snap).problems[0].hasSuffix("The Claude app isn't running."))
        // Not yet 3 hours past the slot: no verdict on it.
        snap.now = at("2026-12-10 10:30")
        #expect(verdict("Follow-up", snap).state == .ok)
        // Just woke: wait before calling it missed.
        snap.now = now
        snap.awakeSince = at("2026-12-10 14:50")
        #expect(verdict("Follow-up", snap).state == .unchecked)
        // Made after the slot: nothing was due yet.
        snap.awakeSince = at("2026-12-10 06:00")
        snap.claudeTasks![0].createdAt = at("2026-12-10 09:00")
        #expect(verdict("Follow-up", snap).state == .ok)
    }

    @Test func claudeRunOutcomes() {
        var snap = snapshot()
        var run = ClaudeRun(sessionID: "local_run", taskID: "follow-up", started: at("2026-12-10 08:00"),
                            lastActivity: at("2026-12-10 08:01"), lastTurnEnded: at("2026-12-10 08:01"), completedTurns: 1)
        snap.claudeRuns["follow-up"] = run
        #expect(verdict("Follow-up", snap).state == .ok)
        #expect(verdict("Follow-up", snap).link?.absoluteString == "claude://claude.ai/epitaxy/local_run")
        run.errorAt = at("2026-12-10 08:01")
        snap.claudeRuns["follow-up"] = run
        #expect(verdict("Follow-up", snap).problems[0].contains("stopped with an error"))
        // The app's own words for the error, and the usage limit by name.
        run.error = "Failed to authenticate. API Error: 403"
        snap.claudeRuns["follow-up"] = run
        #expect(verdict("Follow-up", snap).problems[0].hasSuffix("stopped with an error: Failed to authenticate. API Error: 403"))
        run.error = "You've hit your weekly limit · resets 9am (America/Los_Angeles)"
        snap.claudeRuns["follow-up"] = run
        #expect(verdict("Follow-up", snap).problems[0].contains("hit your weekly usage limit (resets 9am) and didn't finish"))
        run.error = nil
        run.errorAt = nil
        run.completedTurns = 0
        snap.claudeRuns["follow-up"] = run
        #expect(verdict("Follow-up", snap).problems[0].contains("never finished"))
        // An older run doesn't speak for the newest one.
        run.started = at("2026-12-01 08:00")
        snap.claudeRuns["follow-up"] = run
        #expect(verdict("Follow-up", snap).state == .ok)
    }

    @Test func claudeEdgeCases() {
        var snap = snapshot()
        snap.claudeTasks![0].enabled = false
        #expect(verdict("Follow-up", snap).state == .paused)
        snap.claudeTasks = []
        #expect(verdict("Follow-up", snap).problems[0].hasPrefix("Isn't a Claude scheduled task"))
        snap.claudeTasks = nil
        snap.claudeProblem = "it has no scheduledTasks list any more"
        let unreadable = verdict("Follow-up", snap)
        #expect(unreadable.state == .unchecked && unreadable.problems.isEmpty)
        // One-time tasks: missed only if the fire time passed without a run.
        snap.claudeTasks = [ClaudeTask(id: "follow-up", name: "Trip", fireAt: at("2026-12-10 09:00"))]
        #expect(verdict("Follow-up", snap).state == .bad)
        snap.claudeTasks![0].lastRunAt = at("2026-12-10 09:00")
        #expect(verdict("Follow-up", snap).state == .ok)
    }

    @Test func freshAndStatus() {
        var snap = snapshot()
        let path = ("~/Library/Logs/My Backup.log" as NSString).expandingTildeInPath
        snap.files[path] = .modified(at("2026-12-07 12:15"))
        #expect(verdict("Vault backup", snap).problems.first?.contains("more than 2 days ago") == true)
        snap.files[path] = nil
        #expect(verdict("Vault backup", snap).problems.first?.hasSuffix("is missing.") == true)
        snap.files[path] = .unreadable("no permission")
        #expect(verdict("Vault backup", snap).state == .unchecked)

        snap.statuses["inbox-pull"] = .report(JobStatusReport(state: .skipped, summary: "Drive not connected", finished: at("2026-12-10 14:30")))
        #expect(verdict("Inbox pull", snap).state == .ok)
        #expect(verdict("Inbox pull", snap).notes == ["Last run skipped: Drive not connected."])
        snap.statuses["inbox-pull"] = .report(JobStatusReport(state: .failed, summary: "Disk full", finished: at("2026-12-10 14:30")))
        #expect(verdict("Inbox pull", snap).problems == ["Its last run failed: Disk full."])
        snap.statuses["inbox-pull"] = .report(JobStatusReport(state: .ok, finished: at("2026-12-10 10:00")))
        #expect(verdict("Inbox pull", snap).problems[0].hasPrefix("Hasn't reported since"))
        snap.statuses["inbox-pull"] = nil
        #expect(verdict("Inbox pull", snap).state == .bad)
    }

    @Test func jobsMissingFromTheList() {
        var snap = snapshot()
        snap.installed["com.vendor.cleaner"] = "/Library/LaunchDaemons/com.vendor.cleaner.plist"
        snap.installed["com.surprise.agent"] = "/Users/x/Library/LaunchAgents/com.surprise.agent.plist"
        snap.claudeTasks! += [
            ClaudeTask(id: "weekly-new", name: "Weekly new", cron: "0 9 * * 1"),
            ClaudeTask(id: "old-experiment", name: "Old", cron: "0 9 * * 1"),
            ClaudeTask(id: "one-off", name: "One-off", fireAt: at("2026-12-20 09:00")),
            ClaudeTask(id: "paused-weekly", name: "Paused", cron: "0 9 * * 1", enabled: false),
        ]
        let unlisted = JobHealth.evaluate(JobList.parse(sampleList), snap, calendar: pacific).filter(\.unlisted)
        #expect(unlisted.map(\.key) == ["unlisted launchd com.surprise.agent", "unlisted claude weekly-new"])
        #expect(unlisted.allSatisfy { $0.state == .bad })
    }
}

@Suite struct MemoryTests {
    func bad(_ key: String = "Backup") -> JobVerdict { JobVerdict(key: key, name: key, state: .bad, problems: ["Broken."]) }
    func ok(_ key: String = "Backup") -> JobVerdict { JobVerdict(key: key, name: key, state: .ok) }

    @Test func alertsOnceThenDailyThenRecovers() {
        var memory = JobMemory()
        let start = Date(timeIntervalSince1970: 1_000_000)
        #expect(memory.update(with: [ok()], now: start).isEmpty)
        #expect(memory.update(with: [bad()], now: start + 60) == [.turnedBad(bad())])
        #expect(memory.update(with: [bad()], now: start + 3600).isEmpty)
        #expect(memory.update(with: [bad()], now: start + 60 + 86400) == [.stillBad(bad())])
        #expect(memory.update(with: [bad()], now: start + 60 + 86400 + 3600).isEmpty)
        #expect(memory.update(with: [ok()], now: start + 2 * 86400) == [.recovered(ok())])
        #expect(memory.update(with: [ok()], now: start + 3 * 86400).isEmpty)
    }

    @Test func uncheckedKeepsTheLastStateAndGoneJobsAreDropped() {
        var memory = JobMemory()
        let start = Date(timeIntervalSince1970: 1_000_000)
        _ = memory.update(with: [bad(), ok("Other")], now: start)
        var unchecked = bad()
        unchecked.state = .unchecked
        #expect(memory.update(with: [unchecked, ok("Other")], now: start + 60).isEmpty)
        #expect(memory.entries["Backup"]?.state == .bad)
        #expect(memory.update(with: [ok("Other")], now: start + 120) == [.vanished(key: "Backup")])
        #expect(memory.entries["Backup"] == nil)
    }

    @Test func survivesARestart() throws {
        var memory = JobMemory()
        _ = memory.update(with: [bad()], now: Date(timeIntervalSince1970: 1_000_000))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var again = try decoder.decode(JobMemory.self, from: encoder.encode(memory))
        #expect(again.update(with: [bad()], now: Date(timeIntervalSince1970: 1_000_060)).isEmpty)
    }
}
