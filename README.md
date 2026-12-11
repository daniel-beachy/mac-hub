# Mac Hub

A small native macOS menu bar app, written in Swift with Apple's frameworks only. There is no other runtime, web view or local server.

It keeps a MacBook awake with the lid closed while it's on the charger, with the screen off. On battery, a closed lid sleeps normally. It also records what the Mac does (sleep, wake, lid, power, heat, drives, restarts and their causes) into a local SQLite database; see [docs/DIAGNOSTICS.md](docs/DIAGNOSTICS.md). Other jobs can show clickable notifications through it by dropping a small JSON file in a folder; see [docs/ALERTS.md](docs/ALERTS.md). A later milestone adds a watcher for the Mac's background jobs. See [docs/PLAN.md](docs/PLAN.md).

## How keep-awake works

A tiny helper process, `MacHubAwake`, holds one `PreventSystemSleep` power assertion. That is the same assertion `caffeinate -s` creates. It holds it only while all three of these are true:

- the switch is on;
- the Mac is on the charger;
- the Mac isn't too hot.

Tested on an M1 Pro with macOS 26, without an external display:

- **Lid closed on the charger:** a dark wake. The system keeps running and stays on the network, and the screen turns itself off.
- **Unplugged while closed:** macOS sleeps within a second, because it ignores this assertion on battery.
- **Plugged in while closed:** the Mac wakes, the screen lights for a few seconds, then it stays awake with the screen off.

It needs no admin rights and changes no `pmset` settings.

launchd runs the helper as a login agent with `KeepAlive`, so it restarts if it ever exits, and it doesn't depend on the menu app. Quitting the menu leaves keep-awake working. The menu app shows the switch and what a closed lid would do right now; right-clicking its icon flips the switch. It also checks the helper's health: whether its process is running, whether its heartbeat is fresh, and whether macOS really lists its assertion.

## The recorder

The menu app records from its first launch and keeps everything: sleep and wake (dark and full, with reasons), lid, display, screen lock, charger, who holds the Mac awake, heat, apps opened and quit, drives (clean eject, yanked, or lost during sleep or shutdown), network changes, installs and new crash reports. After each boot it writes one line on how the previous boot ended. It also keeps compressed copies of powerd's own logs, which macOS deletes after a week.

launchd runs the menu app as a second launch agent, so it starts at login and is relaunched after a crash, but not after Quit. Its Recent Events submenu and Copy Timeline for Claude item show what it saw; `MacHub --timeline [hours]` prints the same text.

## Alerts

A job writes `{"title": …, "summary": …, "link": …, "source": …}` into `~/Library/Application Support/MacHub/alerts/`, or runs `MacHub --alert --title …`. Mac Hub picks the file up within a second and shows a macOS notification; clicking it opens the link (any link an app on the Mac can open). Each file then moves to `sent/`, or to `rejected/` with a reason. The menu's Recent Alerts submenu lists the last ten, with older ones by day. Details: [docs/ALERTS.md](docs/ALERTS.md).

The menu bar icon:

| Icon | Meaning |
|---|---|
| Steaming cup | A closed lid stays awake now |
| Empty cup | A closed lid sleeps (switch off, on battery, or too hot) |
| Warning triangle | The helper needs attention |

## Build and install

Requirements: macOS 14 or later and Xcode (Swift 6).

```bash
swift test                       # unit tests: keep-awake policy, health checks, recorder, alerts
scripts/build-app.sh --install   # build, sign, install to ~/Applications, (re)start
```

The script signs with the first "Apple Development" identity in the keychain, or with `MACHUB_SIGN_IDENTITY`. Without one it falls back to ad hoc signing. On first launch the app registers its two launch agents (the helper and itself), and macOS shows a "Background Items Added" notice.

## Where things live

| What | Where |
|---|---|
| App | `~/Applications/Mac Hub.app` (the helper and its launchd plist are inside the bundle) |
| Data | `~/Library/Application Support/MacHub/`: `recorder.sqlite`, `powerlogs/`, `reports/`, `alerts/`, and `awake-state.json` (the helper's state) |
| Switch | `defaults read io.github.daniel-beachy.machub keepAwakeEnabled` |
| Logs | `log show --last 1h --predicate 'subsystem == "io.github.daniel-beachy.machub"'` |
| Watched drives | `defaults write io.github.daniel-beachy.machub watchedDrives -array "Drive Name"` |

Nothing the app records ever goes in this repo.

## Uninstall

1. Turn off Mac Hub in System Settings › General › Login Items & Extensions (Allow in the Background).
2. Quit it from its menu.
3. Move `~/Applications/Mac Hub.app` and `~/Library/Application Support/MacHub/` to the Trash.

## What hasn't been verified

- Behavior with an external display connected, which puts macOS in its own clamshell mode, and on Intel Macs.
- Whether the helper can force sleep without admin rights if the Mac were ever awake on battery with the lid closed. It hasn't been needed: in testing, macOS always slept on its own.
