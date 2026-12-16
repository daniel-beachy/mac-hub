# Mac Hub: instructions for agents

A native macOS menu bar app (Swift and Apple frameworks only) that keeps the Mac awake with the lid closed on power and records diagnostics. Later milestones add clickable alerts and a job watcher. This repo is public; the data stays on the Mac.

## Read first

- `docs/PLAN.md` is the agreed design and milestone plan, including the lid test results. Build from it milestone by milestone, and don't re-decide what it settles.
- Project note (status, design agreed, decisions): `~/Library/Mobile Documents/iCloud~md~obsidian/Documents/obsidian-vault/70 Claude/AI Projects/Mac Hub.md`. The playbook is `AI Projects Playbook.md` in the same folder.
- Background notes: `~/brain/ideas/mac-hub/README.md` and `~/brain/home/macbook/README.md`. These are private, so never copy anything from them into this repo.

## Hard rules

- **Lightweight first (Dan, 2026-12-16: "a fundamental core idea").** Mac Hub stays clean, snappy, lightweight and fast. For every design choice, take the least complicated way that works, and add complexity only when it's truly needed: read what's already on disk before asking other scripts to change, prefer a small check over a new subsystem, and keep timers, polling and stored data to what a feature needs.
- **Native only:** Swift with Apple's frameworks. No Node, Python, web views, local servers or third-party packages. If something truly can't be done natively, ask Dan first. Prefer Apple frameworks to shelling out to Apple's command-line tools.
- **Keep-awake stays separate and simple.** `MacHubAwake` depends only on `KeepAwakeKit`, which stays tiny and dependency-free. Recorder, database, alert and job code go in other targets and must never be linked into the helper.
- **No admin rights** unless a feature truly needs them. Dan is OK giving his password, but ask first.
- **Public repo:** no personal data, drive names, real paths from Dan's Mac or recorded data. Those go in settings or in `~/Library/Application Support/MacHub/`.
- **Background jobs:** the helper (a launchd agent) and the app (a login item) have rows in `~/brain/ideas/mac-hub/jobs.md`, which is also the job watcher's list (the `jobsFile` setting). Update them if their behavior changes, and run `MacHub --jobs` after changing a row.

## Layout

- `Sources/KeepAwakeKit`: IDs, the switch setting, `KeepAwakePolicy` (when to hold), `HelperState` (the state file), `HelperHealthCheck`, and `SystemProbe` (read-only IOKit queries).
- `Sources/MacHubAwake`: the helper (`main.swift`).
- `Sources/RecorderKit`: the recorder's SQLite store, models, and the pure logic (shutdown verdicts, drive classification, timeline text). Tested.
- `Sources/AlertKit`: the alert file format (parsing, allowed links) and the alerts folder (pending, sent, rejected). Tested.
- `Sources/JobKit`: the job watcher's pure logic: the jobs list format, cron schedules, the Claude app's task files, the health rules, backup and Time Machine checks (`Backups.swift`) and when to alert. Tested.
- `Sources/MacHub`: the menu bar app (AppKit `NSStatusItem` and `NSMenu`); `Recorder/` holds the live sources (IOKit power, DiskArbitration, `OSLogStore`, `NSWorkspace`, Network); `Alerts/` watches the alerts folder and posts notifications (`UserNotifications`); `Jobs/` gathers job facts (`SMJobCopyDictionary`, files) and runs the watcher.
- `Resources/`: `Info.plist` and the two launchd plists (helper, menu app).
- `docs/DIAGNOSTICS.md`: the database's tables and ready-made queries.
- `docs/ALERTS.md`: the alert file format, the `--alert` command, and what happens to each file.
- `docs/JOBS.md`: the jobs list format, each check, and the `--jobs` command.
- `docs/HANDS-ON-TESTS.md`: the checks only Dan can do at the Mac (lid, charger, USB, restart). Add a step when a feature needs one.
- `scripts/build-app.sh`: builds, signs and, with `--install`, installs and restarts.
- `scripts/make-icon.swift`: draws the app icon in code and writes `Resources/AppIcon.icns`. Rerun it after changing the drawing.

## Working on it

- `swift test` runs the unit tests. Any change to the policy, the health checks, RecorderKit's logic, AlertKit or JobKit needs a test.
- `scripts/build-app.sh --install` rebuilds the app and restarts both processes. Then verify on the Mac:
  - `pmset -g assertions | grep MacHubAwake` shows the hold on power;
  - `cat ~/Library/Application\ Support/MacHub/awake-state.json` shows the helper's state;
  - `/usr/bin/log show --last 10m --predicate 'subsystem == "io.github.daniel-beachy.machub"'` shows its log. Use the full path, because zsh has a `log` builtin.
- Lid behavior can only be tested with Dan closing the lid. The recorder approach from the lid test is in `docs/PLAN.md`.
