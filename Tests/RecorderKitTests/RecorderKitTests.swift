import Foundation
import Testing
@testable import RecorderKit

private func tempStore() throws -> RecorderStore {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("machub-test-\(UUID().uuidString).sqlite")
    return try RecorderStore(url: url)
}

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

@Suite struct StoreTests {
    @Test func eventsRoundTripWithDetails() throws {
        let store = try tempStore()
        let event = RecordedEvent(at: t0, boot: 42, kind: .drive, summary: "Mounted: Test",
                                  details: ["name": .string("Test"), "watched": .bool(true),
                                            "size_bytes": .number(1024), "apps": .list(["A", "B"])])
        let id = try store.record(event)
        let back = try #require(try store.events(from: t0.addingTimeInterval(-1)).first)
        #expect(back.id == id)
        #expect(back.kind == .drive)
        #expect(back.boot == 42)
        #expect(back.details == event.details)
        #expect(back.at == t0)
    }

    @Test func detailsAreQueryableJSON() throws {
        let store = try tempStore()
        try store.record(RecordedEvent(at: t0, kind: .drive, summary: "x", details: ["name": .string("Disk A")]))
        let name = try store.db.query("SELECT json_extract(details, '$.name') FROM events").first?.first?.text
        #expect(name == "Disk A")
    }

    @Test func kindFilterAndOrder() throws {
        let store = try tempStore()
        try store.record(RecordedEvent(at: t0, kind: .sleep, summary: "1"))
        try store.record(RecordedEvent(at: t0.addingTimeInterval(10), kind: .wake, summary: "2"))
        try store.record(RecordedEvent(at: t0.addingTimeInterval(20), kind: .sleep, summary: "3"))
        let sleeps = try store.events(from: t0, kinds: [.sleep], newestFirst: true)
        #expect(sleeps.map(\.summary) == ["3", "1"])
        #expect(try store.lastEvent(kind: .sleep, before: t0.addingTimeInterval(15))?.summary == "1")
    }

    @Test func logLinesAreDeduplicated() throws {
        let store = try tempStore()
        let line = LogLine(at: t0, process: "powerd", subsystem: "com.apple.powerd", category: "sleepWake",
                           message: "Entering Sleep state")
        #expect(try store.record([line, line]) == 1)
        #expect(try store.record([line]) == 0)
        #expect(try store.logLines(from: t0).count == 1)
    }

    @Test func heartbeatsAndMeta() throws {
        let store = try tempStore()
        try store.record(Heartbeat(at: t0, power: "ac", charge: 80, batteryTempC: 30.5, thermal: "nominal",
                                   lidClosed: false, capabilities: 15, holding: true))
        try store.record(Heartbeat(at: t0.addingTimeInterval(60), charge: 81))
        #expect(try store.lastHeartbeat(before: t0.addingTimeInterval(30))?.batteryTempC == 30.5)
        #expect(try store.heartbeats(from: t0).count == 2)
        try store.setMeta("boot", "123")
        #expect(store.meta("boot") == "123")
        try store.setMeta("boot", nil)
        #expect(store.meta("boot") == nil)
    }

    @Test func reopeningKeepsData() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("machub-\(UUID()).sqlite")
        do {
            let store = try RecorderStore(url: url)
            try store.record(RecordedEvent(at: t0, kind: .boot, summary: "hi"))
        }
        let again = try RecorderStore(url: url)
        #expect(try again.events(from: t0).count == 1)
        #expect(again.db.userVersion == RecorderStore.schemaVersion)
    }
}

@Suite struct ShutdownTests {
    let boot = t0.addingTimeInterval(3600)

    @Test func firstRunSaysSo() {
        let v = ShutdownAnalysis.verdict(for: PreviousBootFacts(bootTime: boot), firstRun: true)
        #expect(v.cause == .unknown)
    }

    @Test func announcedRestartIsNormal() {
        let f = PreviousBootFacts(bootTime: boot, lastHeartbeat: boot.addingTimeInterval(-100),
                                  powerOffAt: boot.addingTimeInterval(-90))
        let v = ShutdownAnalysis.verdict(for: f, firstRun: false)
        #expect(v.cause == .normal)
        #expect(v.summary.contains("restart or shut down"))
    }

    @Test func announcedWithInstallIsUpdate() {
        let f = PreviousBootFacts(bootTime: boot, powerOffAt: boot.addingTimeInterval(-90),
                                  installsBetween: ["macOS 26.8"])
        #expect(ShutdownAnalysis.verdict(for: f, firstRun: false).cause == .update)
    }

    @Test func panicWins() {
        let f = PreviousBootFacts(bootTime: boot, shutdownReason: "wdog", powerOffAt: boot,
                                  panicReports: ["panic-full.panic"])
        #expect(ShutdownAnalysis.verdict(for: f, firstRun: false).cause == .panic)
    }

    @Test func watchdogWithoutWarning() {
        let f = PreviousBootFacts(bootTime: boot, shutdownReason: "wdog,reset_in1 ap_restart",
                                  lastHeartbeat: t0)
        let v = ShutdownAnalysis.verdict(for: f, firstRun: false)
        #expect(v.cause == .watchdog)
        #expect(v.summary.contains("60 min"))
    }

    @Test func stuckShutdownFinishedByWatchdog() {
        let f = PreviousBootFacts(bootTime: boot, shutdownReason: "wdog,reset_in1 ap_restart",
                                  powerOffAt: boot.addingTimeInterval(-200), stallReports: ["shutdown_stall_x"])
        let v = ShutdownAnalysis.verdict(for: f, firstRun: false)
        #expect(v.cause == .normal)
        #expect(v.headline.contains("got stuck"))
        #expect(v.headline.contains("watchdog"))
    }

    @Test func noWarningIsUnexpected() {
        let f = PreviousBootFacts(bootTime: boot, lastHeartbeat: t0, mountedDrives: ["Backup"])
        let v = ShutdownAnalysis.verdict(for: f, firstRun: false)
        #expect(v.cause == .unexpected)
        #expect(v.summary.contains("Backup"))
    }

    @Test func notesItWasAsleep() {
        let f = PreviousBootFacts(bootTime: boot, lastHeartbeat: t0, lastSleepAt: t0.addingTimeInterval(5),
                                  lastWakeAt: t0.addingTimeInterval(-600))
        #expect(ShutdownAnalysis.verdict(for: f, firstRun: false).summary.contains("asleep"))
    }
}

@Suite struct DriveTests {
    let volume = DriveInfo(id: "disk4s2", name: "Backup", isExternal: true, protocolName: "USB")
    let internalVolume = DriveInfo(id: "disk3s5", name: "Data", isExternal: false)

    func mounted(_ tracker: inout DriveTracker, at now: Date = t0) {
        _ = tracker.apply(.appeared(volume), context: .init(now: now))
        _ = tracker.apply(.mounted(id: volume.id, path: "/Volumes/Backup"), context: .init(now: now))
    }

    @Test func cleanEject() {
        var tracker = DriveTracker()
        mounted(&tracker)
        let unmount = tracker.apply(.unmounted(id: volume.id), context: .init(now: t0.addingTimeInterval(600)))
        #expect(unmount?.details["cause"] == .string("eject"))
        let gone = tracker.apply(.disappeared(id: volume.id), context: .init(now: t0.addingTimeInterval(605)))
        #expect(gone?.details["verdict"] == .string("clean eject"))
    }

    @Test func yanked() {
        var tracker = DriveTracker()
        mounted(&tracker)
        let gone = tracker.apply(.disappeared(id: volume.id), context: .init(now: t0.addingTimeInterval(600)))
        #expect(gone?.details["verdict"] == .string("yanked"))
        #expect(gone?.summary.hasPrefix("Yanked") == true)
    }

    @Test func lostDuringSleep() {
        var tracker = DriveTracker()
        mounted(&tracker)
        let ctx = DriveTracker.Context(now: t0.addingTimeInterval(3630), lastSleepAt: t0.addingTimeInterval(600),
                                       lastWakeAt: t0.addingTimeInterval(3600))
        let gone = tracker.apply(.disappeared(id: volume.id), context: ctx)
        #expect(gone?.details["verdict"] == .string("lost during sleep"))
    }

    @Test func ejectSoonAfterADarkWakeIsAnEject() {
        // The recorder leaves dark wakes out of the context, so only a real sleep long ago shows.
        var tracker = DriveTracker()
        mounted(&tracker, at: t0.addingTimeInterval(7200))
        let ctx = DriveTracker.Context(now: t0.addingTimeInterval(7230), lastSleepAt: t0, lastWakeAt: t0.addingTimeInterval(60))
        let unmount = tracker.apply(.unmounted(id: volume.id), context: ctx)
        #expect(unmount?.details["cause"] == .string("eject"))
    }

    @Test func refusedWhileLocked() {
        // A new drive plugged in while the Mac is locked: it shows up and is dropped at once.
        var tracker = DriveTracker()
        let locked = DriveTracker.Context(now: t0, screenLocked: true)
        _ = tracker.apply(.appeared(volume), context: locked)
        let gone = tracker.apply(.disappeared(id: volume.id), context: .init(now: t0.addingTimeInterval(0.4), screenLocked: true))
        #expect(gone?.details["verdict"] == .string("not allowed while locked"))
        #expect(gone?.summary.hasPrefix("Not connected: Backup") == true)
        // Unlocked, or there a while: plainly removed.
        var other = DriveTracker()
        _ = other.apply(.appeared(volume), context: locked)
        let later = other.apply(.disappeared(id: volume.id), context: .init(now: t0.addingTimeInterval(60), screenLocked: true))
        #expect(later?.details["verdict"] == .string("removed while not mounted"))
    }

    @Test func unmountedByShutdown() {
        var tracker = DriveTracker()
        mounted(&tracker)
        let ctx = DriveTracker.Context(now: t0.addingTimeInterval(600), powerOffAt: t0.addingTimeInterval(590))
        #expect(tracker.apply(.unmounted(id: volume.id), context: ctx)?.details["cause"] == .string("shutdown"))
    }

    @Test func internalVolumesAreQuiet() {
        var tracker = DriveTracker()
        #expect(tracker.apply(.appeared(internalVolume), context: .init()) == nil)
        #expect(tracker.apply(.mounted(id: internalVolume.id, path: "/x"), context: .init()) == nil)
    }

    @Test func watchedDrivesAreFlagged() {
        var tracker = DriveTracker(watchedNames: ["backup"])
        let out = tracker.apply(.appeared(volume), context: .init())
        #expect(out?.watched == true)
        #expect(out?.details["watched"] == .bool(true))
        _ = tracker.apply(.mounted(id: volume.id, path: "/Volumes/Backup"), context: .init())
        #expect(tracker.mountedExternalNames == ["Backup"])
    }

    @Test func repeatsAreIgnored() {
        var tracker = DriveTracker()
        mounted(&tracker)
        #expect(tracker.apply(.mounted(id: volume.id, path: "/Volumes/Backup"), context: .init()) == nil)
        #expect(tracker.apply(.appeared(volume), context: .init()) == nil)
    }
}

@Suite struct TimelineTests {
    @Test func mergesEventsLogsAndGaps() {
        let events = [RecordedEvent(at: t0, kind: .sleep, summary: "Going to sleep")]
        let logs = [LogLine(at: t0.addingTimeInterval(1), process: "powerd", subsystem: "", category: "",
                            message: "Entering Sleep state")]
        let beats = [Heartbeat(at: t0, batteryTempC: 30, thermal: "nominal"),
                     Heartbeat(at: t0.addingTimeInterval(600), batteryTempC: 32, thermal: "nominal")]
        let text = Timeline.render(events: events, logLines: logs, heartbeats: beats, from: t0,
                                   to: t0.addingTimeInterval(700), timeZone: TimeZone(identifier: "UTC")!)
        let lines = text.split(separator: "\n").map(String.init)
        #expect(lines.contains { $0.contains("sleep") && $0.contains("Going to sleep") })
        #expect(lines.contains { $0.contains("powerd: Entering Sleep state") })
        #expect(lines.contains { $0.contains("No heartbeat for 10 min") })
        #expect(text.contains("30.0–32.0 °C"))
        let sleepIndex = lines.firstIndex { $0.contains("Going to sleep") }!
        let logIndex = lines.firstIndex { $0.contains("Entering Sleep") }!
        #expect(sleepIndex < logIndex)
    }

    @Test func leavesOutRoutineNoise() {
        func line(_ process: String, _ message: String) -> LogLine {
            LogLine(at: t0, process: process, subsystem: "", category: "", message: message)
        }
        #expect(Timeline.isNoise(line("powerd", "Current PerfMode: Unrestricted, Target PerfMode: Restricted")))
        #expect(Timeline.isNoise(line("powerd", "vm.darkwake_mode: 0 -> 0")))
        #expect(Timeline.isNoise(line("powerd", "<private>")))
        #expect(Timeline.isNoise(line("MacHub", "Checked 19 jobs: 0 need a look")))
        #expect(!Timeline.isNoise(line("MacHub", "Checked 19 jobs: 1 need a look")))
        #expect(!Timeline.isNoise(line("powerd", "Entering DarkWake state due to 'Clamshell Sleep'")))
        #expect(!Timeline.isNoise(line("powerd", "DarkWake from Deep Idle [CDNP] : due to wifibt")))

        let periodic = RecordedEvent(at: t0, kind: .assertions, summary: "3 power assertions (every 15 minutes): a, b",
                                     details: ["holders": .string("a: X \"long\"")])
        let atSleep = RecordedEvent(at: t0, kind: .assertions, summary: "3 power assertions (going to sleep): a, b",
                                    details: ["holders": .string("b: Y \"long\"")])
        let text = Timeline.render(events: [periodic, atSleep], logLines: [], heartbeats: [], from: t0, to: t0)
        #expect(!text.contains("[a: X"))
        #expect(text.contains("[b: Y"))
    }
}
