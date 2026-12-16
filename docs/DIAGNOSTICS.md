# Mac Hub diagnostics

Mac Hub's menu app records what the Mac does, from its first launch, and keeps all of it. This page is for whoever reads the data later, person or Claude.

## Quick start

- **Menu:** Recent Events shows the latest non-chatty events and the previous shutdown's cause. Copy Timeline for Claude copies the last 24 hours as plain text.
- **Command line:** prints the same timeline for the last N hours (default 24):

  ```bash
  ~/Applications/Mac\ Hub.app/Contents/MacOS/MacHub --timeline 48
  ```

- **SQL:** `sqlite3 ~/Library/Application\ Support/MacHub/recorder.sqlite`. Times are Unix seconds in `at`; read them with `datetime(at, 'unixepoch', 'localtime')`.

## Where things are

Everything is in `~/Library/Application Support/MacHub/`:

| Path | What |
|---|---|
| `recorder.sqlite` | The database (WAL mode, so `-wal` and `-shm` files sit beside it) |
| `powerlogs/*.asl.lzfse` | Compressed copies of powerd's daily logs from `/var/log/powermanagement`, which macOS deletes after about a week. Decompress with `compression_tool -decode -i <file> -o out.asl` and read with `syslog -f out.asl` |
| `reports/` | Copies of crash, hang, panic and shutdown-stall reports from both `DiagnosticReports` folders |
| `awake-state.json` | The keep-awake helper's current state |

## Tables

### `events`

One row per thing that happened.

| Column | Meaning |
|---|---|
| `at` | When (Unix seconds) |
| `boot` | The boot it happened in: `kern.boottime` in Unix seconds |
| `kind` | See below |
| `summary` | One plain sentence |
| `details` | JSON; query with `json_extract(details, '$.key')` |

| `kind` | When | Useful details |
|---|---|---|
| `boot` | First recorder start after a boot, dated at the boot time. The summary says how the previous boot ended | `cause` (normal, update, panic, watchdog, unexpected, unknown), `headline`, `shutdown_reason`, `last_heartbeat`, `power_off_at`, `apps`, `drives` |
| `recorder_start` | Every start of the menu app | `model`, `macos`, `pid` |
| `power_off` | macOS announced a restart, shutdown or logout | `apps`, `drives` |
| `sleep` | Going to sleep, and why when it's clear (lid closed, on battery). On power while something holds off sleep, closing the lid reads "Lid closed: dark wake" and choosing Sleep reads "Sleep held off: dark wake instead", and `dark_wake` is true: the Mac keeps running, but the display, sound and Bluetooth audio stop (AirPods disconnect). Unplugging during that dark wake adds "Unplugged with the lid closed: going to sleep", since macOS then sleeps without telling apps again. `last_sleep_reason` is left over from the sleep before, so ignore it | `last_sleep_reason`, `power`, `lid_closed`, `dark_wake`, `sleep_wake_uuid` |
| `wake` | Woke, into a dark or full wake. "Back to a full wake after … in dark wake" ends a dark wake. "Didn't actually sleep" means the sleep was cut short (the lid opened again within seconds and macOS's sleep cycle ID didn't change); its `wake_reason` is the old one | `wake_reason`, `wake_type`, `capabilities` (15 full, 9 dark), `sleep_wake_uuid` |
| `capability` | Dark wake ↔ full wake while awake. Not recorded during a sleep or dark wake, which macOS flips these during; the `sleep` and `wake` events cover those | `capabilities`, `from` |
| `lid` | Lid opened or closed | `power` |
| `display` | Display on or off | |
| `screen_lock` | Locked or unlocked. macOS locks on every sleep, even one cut short, and unlocks by itself if the lid opens within the password delay | |
| `power` | Charger plugged or unplugged, or a different charger | `charger_watts`, `charger_name`, `charge`, `lid_closed` |
| `keep_awake` | The helper took or let go of its hold | `reason`, `power`, `thermal` |
| `assertions` | Who holds the Mac awake: at start, each sleep, each wake, and every 15 minutes when it changed | `holders` (process: type "name"), `reason` |
| `thermal` | macOS's thermal state changed | `state`, `battery_temp_c` |
| `battery` | Once a day | `CycleCount`, `AppleRawMaxCapacity`, `DesignCapacity`, ... |
| `app_launch`, `app_quit` | Regular apps opened and quit | `bundle_id`, `pid`, `version` |
| `app_update` | An app came back with a new version. When it relaunched within 2 minutes of quitting, it was most likely its own updater, which stops anything running inside it | `bundle_id`, `from`, `to`, `quit_seconds_before` |
| `hold` | A process started or stopped keeping the Mac awake: anything holding `PreventSystemSleep`, and `caffeinate` of any kind (Mac Hub's own helper has `keep_awake`; macOS's own brief holds, such as WindowServer's at wake, are left out). Checked each minute, so a long job run under `caffeinate` leaves the minute it ended | `process`, `pid`, `held_seconds`, `start_known` |
| `drive` | Disks and volumes appearing, mounting, unmounting and disappearing (external and disk images only). "Around sleep" counts only real sleeps: in a dark wake drives keep running, so a pull then is "Yanked". "Not connected" is a new drive that appeared and vanished within seconds while the screen was locked: macOS's accessory security turned it away | `change`, `cause` (eject, sleep, shutdown), `verdict` (clean eject, yanked, lost during sleep, not allowed while locked, ...), `name`, `volume_uuid`, `watched` |
| `network` | Online or offline, and over what | `interfaces`, `expensive` |
| `install` | An entry from `InstallHistory.plist` (macOS and package installs), found within 5 minutes and dated when it installed | `name`, `version`, `installer` |
| `report` | A new diagnostic report (crash, hang, resource use), found within 5 minutes; a copy is in `reports/` | `file`, `folder` |
| `gap` | No heartbeat for over 3 minutes with no sleep: a hang | `from` |
| `alert` | A job's alert was shown ([ALERTS.md](ALERTS.md)) | `title`, `summary`, `link`, `source`, `file` (its name in `alerts/sent/`), `shown` (false if notifications were off) |
| `job` | The job watcher saw a job turn bad (with its problems), recover, or leave the list ([JOBS.md](JOBS.md)) | `job`, `problems` |
| `warning` | Awake on battery with the lid closed for over a minute; an alert file that was rejected or couldn't be moved; an alert macOS refused to show | `since`, `file`, `reason` |

### `heartbeats`

One row a minute while the Mac is awake: `power`, `charge` (%), `charging`, `battery_temp_c`, `thermal`, `lid_closed`, `capabilities`, `holding` (the keep-awake hold). Gaps between rows are sleep, or a hang if no `sleep` event explains them.

### `log_lines`

Lines copied from the unified log every 5 minutes: powerd's `sleepWake` category (every sleep, dark wake and full wake, with the reason) and Mac Hub's own log. The copied timeline leaves out lines that repeat all day (powerd's performance mode every 30 s, its wake bookkeeping, Mac Hub's "Checked N jobs: 0 need a look"), and lists only holder names for the every-15-minutes `assertions` snapshots; the database keeps them all.

### `meta`

Bookkeeping: the current `boot`, the log cursor, when reports and installs were last checked, and the apps and drives open at the last update (used to describe a shutdown afterwards).

## Settings

Kept in the app's preferences, not in the repo:

```bash
defaults write io.github.daniel-beachy.machub watchedDrives -array "Drive Name"
```

Watched drives are flagged in `drive` events. The recorder reads the list when it starts.

## Queries

How did the Mac end each boot?

```sql
SELECT datetime(at,'unixepoch','localtime') AS booted, json_extract(details,'$.cause') AS cause, summary
FROM events WHERE kind = 'boot' ORDER BY at;
```

Every sleep and wake today, with reasons:

```sql
SELECT datetime(at,'unixepoch','localtime'), kind, summary FROM events
WHERE kind IN ('sleep','wake','capability','lid','power','keep_awake')
  AND at > strftime('%s','now','localtime','start of day','utc') ORDER BY at;
```

Everything that happened to a drive:

```sql
SELECT datetime(at,'unixepoch','localtime'), summary FROM events
WHERE kind = 'drive' AND json_extract(details,'$.name') = 'Drive Name' ORDER BY at;
```

Drives that were yanked or lost while mounted:

```sql
SELECT datetime(at,'unixepoch','localtime'), summary FROM events
WHERE kind = 'drive' AND json_extract(details,'$.verdict') IN ('yanked','lost during sleep','lost during shutdown');
```

Battery temperature per hour (for a heat chart):

```sql
SELECT strftime('%Y-%m-%d %H:00', at, 'unixepoch', 'localtime') AS hour,
       round(avg(battery_temp_c),1) AS avg_c, round(max(battery_temp_c),1) AS max_c
FROM heartbeats GROUP BY hour ORDER BY hour;
```

Hangs (silences with no sleep):

```sql
SELECT datetime(at,'unixepoch','localtime'), summary FROM events WHERE kind = 'gap';
```

powerd's own words around a moment:

```sql
SELECT datetime(at,'unixepoch','localtime'), message FROM log_lines
WHERE at BETWEEN strftime('%s','2026-01-01 03:00','utc') AND strftime('%s','2026-01-01 04:00','utc') ORDER BY at;
```

Why did a long job stop? Find when its `caffeinate` let go, then read everything in the 10 minutes before (an app update, a crash report, a sleep):

```sql
SELECT datetime(at,'unixepoch','localtime'), summary FROM events
WHERE kind = 'hold' AND summary LIKE '%stopped%' ORDER BY at DESC LIMIT 5;

SELECT datetime(at,'unixepoch','localtime'), kind, summary FROM events
WHERE at BETWEEN strftime('%s','2026-01-01 00:40','utc') AND strftime('%s','2026-01-01 00:50','utc')
  AND kind <> 'assertions' ORDER BY at;
```

## What it can't see

- Anything before Mac Hub first started, except powerd's logs and reports macOS still had then.
- Anything before login after a restart: with FileVault on, the Mac waits at the unlock screen and no app runs.
- CPU and GPU temperatures in °C (private API; not used).
- Which processes an app took down with it when it quit. A job run under `caffeinate` shows up through its `hold` event; one without it leaves no trace beyond its own log.
- Who asked for an unmount. Causes are inferred from timing: around sleep, during shutdown, or otherwise an eject.
