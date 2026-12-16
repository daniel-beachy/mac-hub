import Foundation
import Testing
@testable import JobKit

@Suite struct BackupTests {
    let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let folder = "/tmp/Backups/vault"

    func hours(_ h: Double) -> Date { now.addingTimeInterval(-h * 3600) }

    func snap(_ copies: BackupFolder) -> JobSnapshot {
        var snap = JobSnapshot(now: now, awakeSince: hours(48))
        snap.backupFolders[folder] = copies
        return snap
    }

    @Test func readsTheChecks() throws {
        #expect(try JobList.parseCheck(#"backup "~/Backups/my vault" 2d"#) == .backup(folder: "~/Backups/my vault", within: 2 * 86400))
        #expect(try JobList.parseCheck("timemachine") == .timeMachine(backupWithin: 2 * 86400, driveWithin: 7 * 86400))
        #expect(try JobList.parseCheck("timemachine 3d 10d") == .timeMachine(backupWithin: 3 * 86400, driveWithin: 10 * 86400))
        #expect(throws: (any Error).self) { try JobList.parseCheck("backup ~/Backups") }
        #expect(throws: (any Error).self) { try JobList.parseCheck("timemachine soon") }
    }

    @Test func backupFolder() {
        let today = BackupCopy(name: "vault_today.zip", modified: hours(3), size: 2_500_000)
        let yesterday = BackupCopy(name: "vault_yesterday.zip", modified: hours(27), size: 2_400_000)
        var result = JobHealth.backup(folder, 2 * 86400, snap(.copies(newest: today, previous: yesterday, count: 32)), calendar)
        #expect(result.problems.isEmpty)
        #expect(result.backupSummary == "3 h ago, 2.5 MB, 32 copies")

        // Too old.
        let old = BackupCopy(name: "vault_old.zip", modified: hours(80), size: 2_400_000)
        result = JobHealth.backup(folder, 2 * 86400, snap(.copies(newest: old, previous: nil, count: 1)), calendar)
        #expect(result.problems.first?.hasPrefix("Its newest copy is from") == true)
        #expect(result.backupSummary == "3 days ago, 2.4 MB, 1 copy")

        // Shrank to under half: ran but copied too little.
        let tiny = BackupCopy(name: "vault_today.zip", modified: hours(3), size: 900_000)
        result = JobHealth.backup(folder, 2 * 86400, snap(.copies(newest: tiny, previous: yesterday, count: 33)), calendar)
        #expect(result.problems.first?.contains("under half the size of the one before (2.4 MB)") == true)

        // Missing folder, or nothing in it.
        #expect(JobHealth.backup(folder, 86400, snap(.missing), calendar).problems.first?.hasSuffix("is missing.") == true)
        #expect(JobHealth.backup(folder, 86400, snap(.copies(newest: nil, previous: nil, count: 0)), calendar)
            .problems.first?.hasPrefix("There are no copies") == true)
    }

    @Test func readsTimeMachineSettings() {
        let plist: [String: Any] = [
            "AutoBackup": 1, "LastDestinationID": "B",
            "Destinations": [
                ["DestinationID": "A", "SnapshotDates": [hours(500)]],
                ["DestinationID": "B", "LastKnownVolumeName": "Backup Drive", "RESULT": 0,
                 "SnapshotDates": [hours(50), hours(20)], "AttemptDates": [hours(20), hours(30)]],
            ],
        ]
        let facts = TimeMachineFacts.parse(plist)
        #expect(facts.setUp && facts.autoBackup)
        #expect(facts.lastBackup == hours(20) && facts.lastAttempt == hours(20))
        #expect(facts.driveName == "Backup Drive" && facts.lastResult == 0)
        #expect(!TimeMachineFacts.parse(["AutoBackup": 0]).setUp)
    }

    func tm(_ change: (inout TimeMachineFacts) -> Void) -> JobHealth.CheckResult {
        var facts = TimeMachineFacts()
        facts.driveName = "Backup Drive"
        facts.lastBackup = hours(20)
        facts.lastAttempt = hours(20)
        facts.lastResult = 0
        change(&facts)
        var snap = JobSnapshot(now: now, awakeSince: hours(48))
        snap.timeMachine = facts
        return JobHealth.timeMachine(2 * 86400, 7 * 86400, snap, calendar)
    }

    @Test func timeMachine() {
        // Backed up last night, drive since unplugged: fine.
        var result = tm { _ in }
        #expect(result.problems.isEmpty)
        #expect(result.backupSummary == "last backup 20 h ago")
        #expect(tm { $0.driveMountedSince = hours(30) }.backupSummary == "last backup 20 h ago, Backup Drive connected")

        // Drive here all along, but no backup in 3 days.
        result = tm { $0.lastBackup = hours(72); $0.driveMountedSince = hours(100) }
        #expect(result.problems.first?.hasPrefix("No finished backup since") == true)
        #expect(result.problems.first?.hasSuffix("though Backup Drive was connected.") == true)
        // Just plugged in after days away: give it time.
        result = tm { $0.lastBackup = hours(72); $0.driveMountedSince = hours(0.5) }
        #expect(result.problems.isEmpty && result.unchecked)
        // Unplugged since its last backup 3 days ago: not a failure yet.
        result = tm { $0.lastBackup = hours(72); $0.driveLastSeen = hours(71) }
        #expect(result.problems.isEmpty)
        // Not connected for over a week.
        result = tm { $0.lastBackup = hours(200); $0.driveLastSeen = hours(190) }
        #expect(result.problems.first?.hasPrefix("Backup Drive hasn't been connected since") == true)

        // A failed attempt after the last good backup, and automatic backups off.
        result = tm { $0.lastAttempt = hours(2); $0.lastResult = 18; $0.autoBackup = false }
        #expect(result.problems.contains { $0.hasPrefix("Automatic backups are off") })
        #expect(result.problems.contains { $0.contains("failed (code 18)") })

        // macOS won't let Mac Hub read the file: say so, don't guess.
        var locked = JobSnapshot(now: now, awakeSince: hours(48))
        locked.timeMachine = TimeMachineFacts(problem: TimeMachineFacts.needsFullDiskAccess)
        let unread = JobHealth.timeMachine(2 * 86400, 7 * 86400, locked, calendar)
        #expect(unread.unchecked && unread.problems.isEmpty)
        #expect(unread.backupSummary == "not checked: Mac Hub needs Full Disk Access")

        // Not set up at all.
        var snap = JobSnapshot(now: now, awakeSince: hours(48))
        snap.timeMachine = TimeMachineFacts(setUp: false)
        #expect(JobHealth.timeMachine(2 * 86400, 7 * 86400, snap, calendar).problems == ["Time Machine has no backup drive set up."])
    }
}
