# The job watcher

Mac Hub checks every background job on the Mac against a hand-kept list every 5 minutes. It also checks a minute after each wake, and when asked from the menu. It sends an alert when a job turns bad, a reminder at most once a day while the job stays bad, and stays quiet otherwise.

## The jobs list

The list is a Markdown file that people and agents edit by hand. Its location is a setting, never kept in this repo:

```bash
defaults write io.github.daniel-beachy.machub jobsFile "~/path/to/jobs.md"
```

You can also use **Jobs › Choose the Jobs List…** in the menu.

Mac Hub reads three parts of the file:

- **Tables under a heading containing "Running now".** Each row is a job. Its name is the first cell, up to any " (". Its checks are the code spans in the column whose header contains "Mac Hub" (for example "Mac Hub checks"). Other columns are for people.
- **A heading containing "Not watched".** Code spans under it name jobs that run on their own but are left alone on purpose. Mac Hub won't flag them as missing from the list.
- **Every other section is ignored.** Use one for planned jobs, for example.

```markdown
## Running now

| Job | When | Worry if | Mac Hub checks |
|---|---|---|---|
| Vault backup | Daily | No backup in 2 days | `launchd com.example.backup` `fresh "~/Library/Logs/backup.log" 2d` |
| Daily reminders | 8 AM | A missed run | `claude daily-reminders` |

## Not watched

- `launchd com.vendor.updater`: a vendor's own updater.
```

## Checks

| Check | Bad when |
|---|---|
| `launchd <label>` | It isn't loaded, or its last run exited with a nonzero code or a signal |
| `launchd <label> running` | For always-on (`KeepAlive`) jobs: also bad when it isn't running right now |
| `claude <task id>` | A Claude scheduled task missed a run, its last run ended in an error, or its last run never finished (often a permission prompt nobody answered) |
| `fresh "<path>" <age>` | The file, or the newest item in the folder, hasn't changed within the age, or is missing |
| `status <name> [age]` | The job's own status file says `failed`, is missing or unreadable, or is older than the age |
| `backup "<folder>" <age>` | A backup folder's newest copy (a file, not a subfolder) is older than the age, or under half the size of the copy before it (a backup that ran but copied too little). Read as the folder is, so backup scripts don't change. The row also shows in the menu's Backups list, such as "2 h ago, 2.4 MB, 32 copies" |
| `timemachine [backup age] [drive age]` | From Time Machine's settings file (`/Library/Preferences/com.apple.TimeMachine.plist`; macOS only lets apps with Full Disk Access read it, so until Mac Hub has that the row says "not checked"): no backup drive set up; automatic backups off; the last attempt failed; its drive was connected (going by Mac Hub's drive events) but no backup finished within the backup age (default 2 days; a drive plugged in under 2 hours ago gets time first); or its drive hasn't been connected within the drive age (default 7 days). Also in the Backups list |

Ages are written like `30m`, `6h`, `2d` or `1w`. Put a path in double quotes if it contains a space; `~` means the home folder. One check that can't be read (a typo, say) makes its row bad, and the menu says why.

### Claude scheduled tasks

Mac Hub reads the Claude app's own `scheduled-tasks.json` and its run records. Their format is undocumented, so Mac Hub reads them defensively. If they can't be read, those rows show as "not checked" instead of raising false alarms.

- **A missed run:** Mac Hub looks at the latest time the task's cron schedule fired, more than 3 hours ago. If the task hasn't run since that slot, the run was missed. A run that's late because the Mac was asleep still counts. The alert says if the Claude app isn't running.
- **A failed or stuck run:** the newest run ended in an error, or it has made no progress for 2 hours without finishing. The error is quoted from the Claude app; a usage limit reads "hit your weekly usage limit (resets 9am) and didn't finish; run it again after that".
- **Not judged:** paused tasks show as paused. One-time tasks are watched only if a row names them.

### Status files

A job that knows best how it went can write `~/Library/Application Support/MacHub/status/<name>.json` at the end of each run:

```json
{ "state": "skipped", "summary": "Drive not connected", "finished": "2026-12-10T10:00:00Z" }
```

- **`state`:** `ok`, `failed` or `skipped`. `skipped` counts as fine. If skipping too long is a problem (a drive away for 14 days, say), the job writes `failed` itself.
- **`finished`:** an ISO 8601 time.

## What Mac Hub flags without a row

- **A launch agent or daemon** that isn't in the list or under "Not watched". It looks in `~/Library/LaunchAgents`, `/Library/LaunchAgents` and `/Library/LaunchDaemons`, and skips Apple's own.
- **A repeating, enabled Claude scheduled task** that isn't in the list.
- **A row whose job is gone.**

## When it alerts

- **A job turns bad:** an alert from "Job watcher". Clicking it opens the run in Claude, the job's log, or the jobs list.
- **More than 3 jobs turn bad in one check:** a single alert names them all.
- **A job stays bad:** a reminder once a day.
- **A job recovers:** a `job` event in the recorder, and no alert.
- **Right after a wake:** checks that depend on time wait 30 minutes, so jobs can catch up first.

Alerts go through the alerts folder like any other ([ALERTS.md](ALERTS.md)), so they're kept under Recent Alerts too. What the watcher remembers between checks is in `jobs-state.json` in the data folder.

## From the command line

```bash
"$HOME/Applications/Mac Hub.app/Contents/MacOS/MacHub" --jobs            # check the configured list once
"$HOME/Applications/Mac Hub.app/Contents/MacOS/MacHub" --jobs other.md   # or another file
```

It prints one line per job, problems first. It exits 1 if any job needs a look. After adding or changing a row, run it to see the row come out `ok`.
