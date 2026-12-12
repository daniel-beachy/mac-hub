import Foundation
import Testing
@testable import RecorderKit

@Suite struct DetectiveTests {
    let caffeinate = AwakeHolder(pid: 4242, process: "caffeinate")
    let other = AwakeHolder(pid: 7, process: "backupd")

    @Test func holdersStartAndStop() {
        var tracker = HoldTracker()
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        // Already holding when the recorder starts: no event, and its start isn't known.
        #expect(tracker.update([caffeinate], now: t0).isEmpty)
        #expect(tracker.update([caffeinate, other], now: t0 + 60) == [.started(other)])
        #expect(tracker.update([caffeinate, other], now: t0 + 120).isEmpty)
        let end: Date = t0 + 6 * 3600 + 720
        let changes = tracker.update([], now: end)
        let expected: [HoldTracker.Change] = [.stopped(other, heldFor: 22_260, knownStart: true),
                                              .stopped(caffeinate, heldFor: 22_320, knownStart: false)]
        #expect(changes == expected)
        #expect(HoldTracker.summary(changes[1]) == "caffeinate (pid 4242) stopped keeping the Mac awake, after at least 6 h 12 min")
        #expect(HoldTracker.summary(changes[0]) == "backupd (pid 7) stopped keeping the Mac awake, after 6 h 11 min")
        // A new caffeinate is a new holder.
        let again = AwakeHolder(pid: 5000, process: "caffeinate")
        #expect(tracker.update([again], now: t0 + 7 * 3600) == [.started(again)])
    }

    @Test func whoIsWatched() {
        #expect(AwakeHolder.isWatched(process: "caffeinate", type: "PreventDiskIdle"))
        #expect(AwakeHolder.isWatched(process: "backupd", type: "PreventSystemSleep"))
        #expect(!AwakeHolder.isWatched(process: "MacHubAwake", type: "PreventSystemSleep"))
        #expect(!AwakeHolder.isWatched(process: "sharingd", type: "PreventUserIdleSystemSleep"))
        #expect(HoldTracker.duration(30) == "under a minute")
        #expect(HoldTracker.duration(3600) == "1 h")
    }

    @Test func appUpdates() {
        #expect(AppUpdates.summary(name: "Claude", from: "1.0", to: "1.1", quitAgo: 4.2)
                == "Claude updated from 1.0 to 1.1, relaunching 4 s after it quit (anything running inside it was stopped)")
        #expect(AppUpdates.summary(name: "Claude", from: "1.0", to: "1.1", quitAgo: 3600) == "Claude updated from 1.0 to 1.1")
        #expect(AppUpdates.summary(name: "Claude", from: "1.0", to: "1.1", quitAgo: nil) == "Claude updated from 1.0 to 1.1")
        #expect(AppUpdates.summary(name: "Claude", from: "1.1", to: "1.1", quitAgo: 4) == nil)
        #expect(AppUpdates.summary(name: "Claude", from: nil, to: "1.1", quitAgo: 4) == nil)
    }

    @Test func sleepCutShort() {
        #expect(SleepWords.goingToSleep(lidClosed: true, power: "battery")
                == "Going to sleep: lid closed on battery (keep-awake only works on power)")
        #expect(SleepWords.goingToSleep(lidClosed: true, power: "ac") == "Going to sleep: lid closed")
        #expect(SleepWords.goingToSleep(lidClosed: false, power: "battery") == "Going to sleep on battery")
        #expect(SleepWords.goingToSleep(lidClosed: nil, power: "ac") == "Going to sleep")
        // Lid shut and opened again within a second: same sleep cycle, old wake reason.
        #expect(SleepWords.woke(capability: "full wake", reason: "old", afterSleeping: 0.6, sameCycle: true)
                == "Didn't actually sleep: back in a full wake under a second after it started")
        #expect(SleepWords.woke(capability: "full wake", reason: "old", afterSleeping: 3.4, sameCycle: true)
                == "Didn't actually sleep: back in a full wake 3 s after it started")
        // A real sleep starts a new cycle, however short.
        #expect(SleepWords.woke(capability: "full wake", reason: "lid", afterSleeping: 3, sameCycle: false)
                == "Woke into a full wake: lid")
        #expect(SleepWords.woke(capability: "dark wake", reason: "RTC", afterSleeping: 900, sameCycle: true)
                == "Woke into a dark wake: RTC")
        #expect(SleepWords.woke(capability: "full wake", reason: "lid", afterSleeping: nil, sameCycle: true)
                == "Woke into a full wake: lid")
    }
}
