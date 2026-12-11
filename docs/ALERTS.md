# Alerts

Any job on the Mac can show a macOS notification through Mac Hub. When someone clicks the notification, its link opens. The job doesn't need to know anything about notifications: it drops a small JSON file in a folder, and Mac Hub, which is always running, does the rest.

## Sending one

Write a file ending in `.json` into `~/Library/Application Support/MacHub/alerts/`:

```json
{
  "title": "Brain follow-up",
  "summary": "2 reminders due",
  "link": "claude://claude.ai/epitaxy/<session id>",
  "source": "brain-follow-up"
}
```

| Field | Required | What it does |
|---|---|---|
| `title` | yes | The notification's bold line. Longer than 120 characters is cut short. |
| `summary` | no | The text under it. Cut at 500 characters. |
| `link` | no | What a click opens: any link some app on the Mac handles, such as `claude:`, `obsidian:`, `https:`, `http://localhost:…` for a local hub, another app's own scheme, or a `file:` link to a file that exists. A link nothing can open is rejected, since the click would do nothing. |
| `source` | no | Which job sent it. Shown under the title, and it groups the job's notifications together. A slug such as `brain-follow-up` is shown as "Brain follow up"; anything with capitals or spaces is shown as written. |
| `id` | no | A later alert with the same `id` replaces the earlier notification instead of adding another, which suits a daily status. |

Other fields are ignored.

**Write the file in one step,** so Mac Hub never reads half of it. Write to a name ending in `.tmp`, then rename it to `.json`; Mac Hub skips `.tmp` files and hidden files. A file that still isn't valid JSON five seconds after it was written is rejected.

The easiest way is the app's own command. It runs the same checks the app does, and writes the file safely:

```bash
"$HOME/Applications/Mac Hub.app/Contents/MacOS/MacHub" --alert \
  --title "Backup finished" --summary "312 GB copied" \
  --link "obsidian://open?vault=Notes&file=Backups" --source backup
```

It prints the file's path, or an error and exit status 1 if the alert isn't valid. Mac Hub doesn't need to be running: the file waits in the folder until Mac Hub starts.

## What happens to the file

Mac Hub watches the folder with a kqueue file watch, so it doesn't poll. A new file is picked up within a second.

- **Valid:** Mac Hub moves the file to `alerts/sent/`, with the time added to its name, then shows the notification. If the file was written more than two minutes before it was shown, for example while Mac Hub wasn't running, the notification says when.
- **Invalid:** Mac Hub moves the file to `alerts/rejected/`, with a `.reason.txt` file beside it saying what was wrong.

Nothing is deleted.

Every alert is also recorded in the recorder's database (`kind = 'alert'`), and a rejected file is recorded as a `warning`. The menu's **Recent Alerts** submenu lists the last 10 alerts, and **Older Alerts** inside it lists the 300 before those, by day. Clicking one opens its link again, which helps when a notification was missed. Nothing is ever dropped from the database or `sent/`; the menu just stops listing them.

## Settings

The first time Mac Hub starts with alerts, macOS asks whether it may send notifications. If they're turned off, alerts still arrive and are listed under Recent Alerts, but no banners show. The menu then shows **Turn On Notifications for Mac Hub…**, which opens the right page in System Settings. Banner or Alert style, sounds and Focus are set there too.

**Send a Test Alert,** under Recent Alerts, sends an alert through the same folder as any job's. Clicking it opens this page.

## Checking from the command line

```bash
ls ~/Library/Application\ Support/MacHub/alerts/{sent,rejected}
cat ~/Library/Application\ Support/MacHub/alerts/rejected/*.reason.txt
sqlite3 ~/Library/Application\ Support/MacHub/recorder.sqlite \
  "SELECT datetime(at,'unixepoch','localtime'), summary, json_extract(details,'$.link')
   FROM events WHERE kind = 'alert' ORDER BY at DESC LIMIT 10"
```
