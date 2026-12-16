# Mac Hub plan

Design agreed 2026-12-10, after the lid test. Milestones 1 (keep-awake), 2 (diagnostics recorder), 3 (clickable alerts, [ALERTS.md](ALERTS.md)) and 4 (job watcher, [JOBS.md](JOBS.md)) are built and installed. The brain follow-up sends its alerts through it since 2026-12-10.

Mac Hub is a native macOS menu bar app, in Swift with Apple's frameworks only. It keeps the Mac awake with the lid closed while plugged in, records what the Mac does, shows clickable alerts that jobs drop in a folder, and watches the Mac's background jobs.

## Agreed

- **Native only.** The app uses Swift with Apple's frameworks: no other runtime, no web view, no local server. It gets no admin rights unless a feature truly needs them. The owner is fine entering his password for a root helper if one ever does; that is plan B, not the plan.
- **Minimum version: a menu bar app and macOS notifications.** No Dock icon and no window. A fuller hub window, in the spirit of the other hubs, can come later if use calls for it.
- **The keep-awake helper is its own tiny process.** The menu shows whether it's healthy.
- **Diagnostics:** record everything from day one, keep all of it, and revisit retention in a year or two.
- **Phone pushes:** later.
- **Public repo.** The code is generic. Drive names, file paths and everything the app records stay on the Mac.
- **Boundary with Claude Hub, a separate project:**
  - Mac Hub checks that scheduled tasks ran.
  - Claude Hub owns session history and the search and analysis of AI chats.
  - Mac Hub watches Claude Hub's jobs like any other job.

## Lid test results (2026-12-10)

The test ran on a 14-inch M1 Pro with macOS 26.7.3 and a 65 W USB-C charger, with no external drive and no USB devices attached. A recorder sampled the Mac every 2 seconds, and the powerd log was read afterward.

| Test | What happened |
|---|---|
| A: charger, no hold, lid closed 1 min | Slept 5 s after the close (`Clamshell Sleep`). Woke 3 s later into a dark wake because of network traffic (`wifibt`), slept again 45 s later, and woke fully when the lid opened. Same pattern as before the update. |
| B: charger, `PreventSystemSleep` hold (`caffeinate -s`), lid closed 2.5 min | `Entering DarkWake state due to 'Clamshell Sleep'`, and the display turned off by itself. No missed samples, the router answered throughout, and a message sent from the phone got through. No light at the lid's edge. Opening the lid gave `DarkWake to FullWake`. |
| C: hold on, lid closed, charger unplugged | Within 1 s of the unplug: `Entering Sleep state due to 'Clamshell Sleep' … Using Batt`. macOS lets go of the hold on battery by itself. |
| E: asleep on battery, lid closed, charger plugged in | It woke (`USB-C_plug`) and briefly went to a full wake (`due to Notification`), with the display on for about 4 s. Then `Entering DarkWake state due to 'Notification Wake Back to Sleep'`, and it stayed awake and reachable on the charger. |
| D: battery, hold on, lid closed 1 min | Normal sleep 5 s after the close. The hold counts for nothing on battery (`PreventSystemSleep` = 0). |

What this means for the design:

- **One power assertion does the whole job:** `PreventSystemSleep` while on the charger. No admin rights, no `pmset` changes and no screen-off step are needed.
- **macOS already handles power changes with the lid closed** on this Mac, so there's no need for a Power Protect-style helper. Mac Hub still watches for the case and records it.
- **The one rough edge:** plugging in with the lid closed turns the display on for about 4 s. Dan is fine with that (2026-12-10), so the helper doesn't try to fight it. If it ever matters, the fix to try is `IORequestIdle` on the display wrangler.

## What was checked on this Mac

- Build tools: Xcode 27.1 and Swift 6.4, plus an Apple Development signing certificate. Signing with that certificate gives the app a stable identity, so its permissions survive rebuilds. Ad hoc signing would lose them on every build.
- A small Swift test program, run without admin rights, could read all of these:
  - lid state, power source, "Wake Type" and system capabilities (15 is a full wake; 9, CPU and network only, is a dark wake);
  - the previous shutdown's reason (`kern.shutdownreason`) and the boot time;
  - the unified log, through `OSLogStore`;
  - launchd job status, including the last exit code, through `SMJobCopyDictionary` (deprecated, but it still works).
- powerd's own log files (`/var/log/powermanagement/*.asl`) are readable by any user. macOS keeps only about 7 days of them, at 4 to 6 MB a day, which compresses to about 0.9 MB.
- The Claude app keeps every scheduled task's cron schedule, `enabled` flag and `lastRunAt` in its own `scheduled-tasks.json`, and each run's session record carries `scheduledTaskId`. This format is undocumented, so Mac Hub reads it defensively and reports when it can't parse it, instead of raising false alarms.

## Shape of the app

- **One app, two processes.** `Mac Hub.app` lives in `~/Applications`:
  1. **The keep-awake helper:** small, with no database, no UI and no dependency on the rest of the code. launchd starts it at login and restarts it if it exits. It reads one on/off switch and nothing else.
  2. **The menu bar app:** the switch, status, the diagnostics recorder, the alert watcher and the job watcher. Since milestone 2 it runs as its own launch agent (`KeepAlive` on unsuccessful exit): launchd starts it at login and relaunches it after a crash, but not after Quit. Opening it by hand reloads the agent and hands over to launchd's copy. The "Start at Login" menu item went away with this; turning it off is done in System Settings.
- **The menu, in order:**
  1. The switch ("Keep awake with lid closed on power").
  2. A status line ("On power · lid closed · awake 2 h").
  3. Helper health. "Keep-awake helper: running, holding" when macOS really shows the hold. A warning when the helper isn't running, or when the switch is on, the Mac is on the charger and macOS shows no hold.
  4. Recent events, then job health.
  5. "Copy timeline for Claude", "Open data folder", the database size, and Quit.
- **Build:** a Swift package with three targets (core library, app, helper), plus `scripts/build-app.sh`. The script assembles the `.app` bundle, signs it with the Apple Development certificate and installs it. There's no Xcode project to hand-edit. Tests run with `swift test`.
- **Data:** everything goes in `~/Library/Application Support/MacHub/`: the SQLite database (the system `libsqlite3`), the alert drop folder and the job status folder.

## 1. Keep-awake

| Power | Lid | Switch | What happens | How |
|---|---|---|---|---|
| Charger | Open | any | Normal macOS | The charger settings already never idle-sleep |
| Charger | Closed | On | Awake, screen off, reachable | `PreventSystemSleep` hold (test B) |
| Charger | Closed | Off | Normal clamshell sleep | No hold |
| Battery | Closed | any | Sleeps | macOS ignores the hold on battery (tests C and D) |
| Plugged in while closed | Closed | On | Wakes, then stays awake | Test E; the screen lights for about 4 s |
| Mac gets hot (thermal state "serious") | Closed | On | Lets go so it can sleep, then holds again once it's cool | The helper releases the hold. Asleep, it can't run, so it takes the hold back at the next dark wake (network or maintenance). A timed wake would need admin rights, so none is used. Not tested yet. |

- **The switch is on by default** and survives restarts.
- **Records, not messages:** the helper logs each decision to the unified log under its own subsystem, and the recorder collects those lines.
- **Battery backstop:** if the Mac is ever awake on battery with the lid closed for over a minute, the recorder raises an alert. Milestone 1 also checks whether the helper can force sleep without admin rights.

## 2. Diagnostics recorder

Recording starts the first time the app launches. When in doubt, keep it.

| What | Where it comes from |
|---|---|
| Sleep, wake, dark wake | IOKit system-power callbacks, the IORegistry's system capabilities, and `NSWorkspace` wake notifications |
| Why it woke or slept | powerd and kernel lines from the unified log (`OSLogStore`), pulled every few minutes, plus a daily compressed copy of powerd's log files |
| Display on and off | `NSWorkspace` screen sleep and wake notifications |
| Lid open and close | Clamshell notifications from the IOPMrootDomain |
| Charger plugged and unplugged, charge level, charger wattage | IOPowerSources |
| Who is holding the Mac awake | A snapshot of power assertions by process at each sleep, each wake and every 15 minutes |
| Restarts and shutdowns | At every launch: boot time, `kern.shutdownreason`, the last heartbeat before the gap, macOS installs (`InstallHistory.plist`), and new panic and shutdown-stall reports. On "will power off": a snapshot of running apps and mounted drives. Then one summary line per boot: "Previous shutdown: cause, what was running, which drives were attached." |
| Apps opened and quit | `NSWorkspace` launch and terminate notifications |
| Drives | DiskArbitration: appeared, mounted, unmounted, ejected, disappeared, plus who asked for an unmount. Each event is classified as a clean eject, yanked, or unmounted by sleep or shutdown. Watched drives are flagged. |
| Heartbeat | One row a minute. A gap without a sleep event means a hang, a crash or power loss. |
| Heat | Thermal state changes (`ProcessInfo`), and the battery temperature with each heartbeat (`AppleSmartBattery` `Temperature` in the IORegistry, readable without admin; 30.5 °C on the first check). CPU and GPU temperatures in °C need a private sensor API, so ask Dan first. A heat chart is one of Dan's many ideas for a later hub window, not what the window is built around. |
| Also | Battery health once a day, network changes, screen lock and unlock |

- **For Claude:** `docs/DIAGNOSTICS.md` describes the tables and gives ready-made `sqlite3` queries. The "Copy Timeline for Claude" menu item copies the last 24 hours as plain text, and `MacHub --timeline [hours]` prints it.
- **Before login:** nothing runs. With FileVault on, a Mac that restarts on its own (a crash, a panic) waits at the unlock screen until someone types the password, so neither Mac Hub nor Claude can come back by itself. Considered 2026-12-10: there is no fix short of turning FileVault off for automatic login. The boot line explains such restarts afterwards.

## 3. Clickable alerts

- Any job writes a small JSON file into `~/Library/Application Support/MacHub/alerts/`:

  ```json
  { "title": "Brain follow-up", "summary": "2 reminders due", "link": "claude://claude.ai/epitaxy/<session id>", "source": "brain-follow-up" }
  ```

- A folder watcher (not polling) picks the file up within a second, and Mac Hub posts a macOS notification. Clicking it opens the link.
- Any link an app on the Mac can open (Dan, 2026-12-10: other hubs may want their own links later). A link nothing opens is rejected.
- **Still open (Dan, 2026-12-11):** whether every hub sends its notifications through Mac Hub or keeps its own. Watch how it goes before deciding.
- Each processed file moves to `alerts/sent/`, or to `alerts/rejected/` with a reason. Nothing is deleted.
- **First user:** the brain follow-up task. Changing that standing task needs its owner's OK, in milestone 3.

## 4. Job watcher

- **Sources:** `jobs.md` (the human list) is compared against the LaunchAgents and the enabled Claude scheduled tasks. Mac Hub flags jobs that exist but aren't listed, and listed jobs that are gone.
- **Health, per kind of job:**
  - launchd: last exit code, and how fresh the job's log or output is;
  - Claude tasks: whether the last run happened when the cron schedule said it should, with some grace;
  - jobs that can report: an optional status file (`status/<job>.json`: ok, failed or skipped, a summary, the finish time). "Skipped: drive not connected" counts as healthy until the drive has been away too long.
- **Alerts:** a notification when a job turns bad, a reminder at most once a day while it stays bad, and silence otherwise.
- **Bookkeeping:** Mac Hub's own two processes get rows in `jobs.md`.
- **Built 2026-12-11, with these choices:**
  - The list stays in the owner's private notes, not this public repo; its path is the `jobsFile` setting. Each row gets a "Mac Hub checks" column of short code spans (`launchd`, `claude`, `fresh`, `status`), so people and agents keep editing one Markdown file. A "Not watched" section holds jobs left alone on purpose.
  - Unlisted jobs: third-party plists in `~/Library/LaunchAgents`, `/Library/LaunchAgents` and `/Library/LaunchDaemons`, and enabled repeating Claude tasks. One-time and paused Claude tasks are ignored unless a row names them.
  - Claude runs: a slot counts as missed 3 hours after its cron time; a run that ended in an error (`errorAt`) or made no progress for 2 hours is bad. Session records are read only when they change.
  - Time-based checks wait 30 minutes after a wake. More than 3 alerts from one check become one.
  - Alerts go through the alerts folder, so they share Recent Alerts and history. `MacHub --jobs` prints the same check for agents.

## Milestones

Each one ends with something to try; the steps are in [HANDS-ON-TESTS.md](HANDS-ON-TESTS.md).

1. **Keep-awake helper, menu switch with helper health, starts at login.** Try it: on the charger, close the lid, and a Claude session keeps working with the screen dark; unplug, and it sleeps; plug back in with the lid closed. Then live with it for a few days.
2. **Diagnostics recorder.** Try it: sleep and wake, a restart, and a USB stick plugged in with the lid closed, ejected cleanly, then pulled out. Then read the timeline.
3. **Clickable alerts**, and the brain follow-up switched to them. Built 2026-12-10, with an app icon (`scripts/make-icon.swift`; Dan picked the pulse version).
4. **Job watcher**, with alerts only when something's wrong. Built 2026-12-11 ([JOBS.md](JOBS.md)).
5. **Later, each asked about first:** a hub window (Dan has many ideas for it), phone pushes, Time Machine and Backblaze checks (Time Machine and the backup folders built 2026-12-16; Backblaze once it's installed), drive free space and SMART, and staying awake on battery while a Claude session works (Dan, 2026-12-12: for when the Mac wasn't plugged in; needs admin for `pmset disablesleep`, with a battery floor, a time limit and the heat rule).
